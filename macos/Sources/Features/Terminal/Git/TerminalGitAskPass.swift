import Darwin
import Foundation
import os

/// One private socket per remote operation. The helper sends a Git prompt over
/// the socket and prints only the reply to Git's private askpass pipe.
final class TerminalGitAskPass: Sendable {
    enum Field: Sendable {
        case username, password
    }

    struct Prompt: Sendable {
        let field: Field
        let host: String

        init?(_ text: String) {
            let field: Field
            let prefix: String
            if text.hasPrefix("Username for '") {
                field = .username
                prefix = "Username for '"
            } else if text.hasPrefix("Password for '") {
                field = .password
                prefix = "Password for '"
            } else {
                return nil
            }
            let address = text.dropFirst(prefix.count).prefix { $0 != "'" }
            guard let url = URLComponents(string: String(address)),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty else { return nil }
            self.field = field
            self.host = url.port.map { "\(host):\($0)" } ?? host
        }
    }

    struct Request: Sendable {
        let prompt: Prompt
        let reply: @Sendable (String) -> Void
        let cancel: @Sendable () -> Void
    }

    private struct State {
        var cancelled = false
        var closed = false
        var client: (fd: Int32, id: UUID)?
        var answers: [String] = []
        var cancellationWake: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let directory: URL
    private let listener: DispatchSourceRead
    private let onRequest: @Sendable (Request) -> Void
    let environment: [String: String]

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    init(onRequest: @escaping @Sendable (Request) -> Void) throws {
        // Keep the path within sockaddr_un's limit even when macOS TMPDIR is long.
        let directory = URL(fileURLWithPath: "/tmp/jat-git-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let helper = directory.appendingPathComponent("askpass")
        let socket = directory.appendingPathComponent("prompt.sock")
        do {
            try #"""
            #!/bin/sh
            answer=$(printf '%s\n' "$1" | /usr/bin/nc -U -w 120 "$JAT_GIT_ASKPASS_SOCKET") || exit 1
            [ -n "$answer" ] || exit 1
            printf '%s\n' "$answer"

            """#.write(to: helper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            let fd = try Self.listen(at: socket.path)
            self.directory = directory
            self.onRequest = onRequest
            environment = ["GIT_ASKPASS": helper.path, "JAT_GIT_ASKPASS_SOCKET": socket.path]
            listener = DispatchSource.makeReadSource(fileDescriptor: fd,
                                                       queue: DispatchQueue(label: "dev.royy.jat.git.askpass"))
            listener.setEventHandler { [weak self] in self?.acceptPrompt(from: fd) }
            listener.setCancelHandler { Darwin.close(fd) }
            listener.resume()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { finish() }

    func cancel() {
        let wake = state.withLock {
            $0.cancelled = true
            Self.closeClient(&$0)
            return $0.cancellationWake
        }
        wake?()
    }

    func setCancellationWake(_ wake: (@Sendable () -> Void)?) {
        let cancelled = state.withLock {
            $0.cancellationWake = wake
            return $0.cancelled
        }
        if cancelled { wake?() }
    }

    func finish() {
        state.withLock {
            $0.closed = true
            Self.closeClient(&$0)
            $0.answers.removeAll()
        }
        listener.cancel()
        try? FileManager.default.removeItem(at: directory)
    }

    func scrub(_ data: Data) -> Data {
        let answers = state.withLock { $0.answers }
        guard !answers.isEmpty else { return data }
        var output = String(decoding: data, as: UTF8.self)
        for answer in answers.sorted(by: { $0.count > $1.count }) {
            output = output.replacingOccurrences(of: answer, with: "[redacted]")
            if let encoded = answer.addingPercentEncoding(withAllowedCharacters: .alphanumerics), encoded != answer {
                output = output.replacingOccurrences(of: encoded, with: "[redacted]", options: .caseInsensitive)
            }
        }
        return Data(output.utf8)
    }

    private static func closeClient(_ state: inout State) {
        if let client = state.client {
            state.client = nil
            Darwin.close(client.fd)
        }
    }

    private func acceptPrompt(from fd: Int32) {
        let client = Darwin.accept(fd, nil, nil)
        guard client >= 0 else { return }
        _ = fcntl(client, F_SETFL, 0)
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == geteuid() else {
            Darwin.close(client)
            return
        }
        var yes: Int32 = 1
        var ioTimeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &ioTimeout, socklen_t(MemoryLayout.size(ofValue: ioTimeout)))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &ioTimeout, socklen_t(MemoryLayout.size(ofValue: ioTimeout)))
        // Read only a bounded prompt. The socket remains private even if a
        // configured helper sends something other than an HTTPS credential prompt.
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 1024)
        while bytes.count < 8192 && !bytes.contains(10) {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(client, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        guard bytes.contains(10), let prompt = Prompt(String(decoding: bytes.prefix { $0 != 10 }, as: UTF8.self)) else {
            Darwin.close(client)
            return
        }
        let id = UUID()
        let accepted = state.withLock {
            guard !$0.closed, !$0.cancelled, $0.client == nil else { return false }
            $0.client = (client, id)
            return true
        }
        guard accepted else { Darwin.close(client); return }
        onRequest(Request(prompt: prompt, reply: { [weak self] in self?.reply($0, to: id) },
                          cancel: { [weak self] in self?.cancel() }))
    }

    private func reply(_ answer: String, to id: UUID) {
        let data = Data((answer + "\n").utf8)
        state.withLock {
            guard let client = $0.client, client.id == id else { return }
            defer { Self.closeClient(&$0) }
            guard !answer.isEmpty, data.count <= 4096,
                  !answer.contains("\n"), !answer.contains("\r"), !answer.contains("\0") else { return }
            $0.answers.append(answer)
            data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var offset = 0
                while offset < buffer.count {
                    let count = Darwin.write(client.fd, base.advanced(by: offset), buffer.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    offset += count
                }
            }
        }
    }

    private static func listen(at path: String) throws -> Int32 {
        let failure = TerminalGit.Failure(message: "Couldn’t open Git’s credential prompt. Authenticate in a terminal and retry.")
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure }
        var success = false
        defer { if !success { Darwin.close(fd) } }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw failure }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) >= 0 else { throw failure }
        success = true
        return fd
    }
}
