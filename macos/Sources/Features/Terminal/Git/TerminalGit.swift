import Darwin
import Foundation
import os

enum TerminalGit {
    struct LineCounts: Equatable {
        let additions: Int
        let deletions: Int
    }

    struct Change: Identifiable, Equatable {
        struct ID: Hashable {
            let path: String
            let staged: Bool
        }

        let id: ID
        let status: Character
        let previousPath: String?
        var counts: LineCounts?
        var path: String { id.path }
        var staged: Bool { id.staged }
    }

    struct Snapshot: Equatable {
        var branch = ""
        var head: String?
        var upstream: String?
        var ahead: Int?
        var behind: Int?
        var operation: OperationState?
        var conflicts: [String] { changes.filter { $0.status == "U" }.map(\.path) }
        var changes: [Change] = []
    }

    struct Worktree: Identifiable, Equatable {
        let path: String
        let branch: String?
        let bare: Bool
        let prunable: Bool
        var id: String { path }
    }

    struct Context: Equatable {
        let repository: String
        let worktrees: [Worktree]
        let branches: [String]
        let remotes: [String]
    }

    struct Commit: Identifiable, Equatable {
        let id: String
        let parents: [String]
        let subject: String
        let author: String
        let date: Date
    }

    struct Ref: Equatable {
        let id: String
        let name: String
    }

    struct GraphRow: Equatable {
        struct Edge: Equatable {
            let from: Int
            let to: Int
            let color: Int
        }

        let lane: Int
        let color: Int
        let incoming: [Edge]
        let outgoing: [Edge]
    }

    struct GraphLanes {
        private struct Lane {
            let id: String
            let color: Int
        }

        private var lanes: [Lane] = []
        private var nextColor = 0

        mutating func append(_ commit: Commit) -> GraphRow {
            let before = lanes
            let column: Int
            let color: Int
            if let index = lanes.firstIndex(where: { $0.id == commit.id }) {
                column = index
                color = lanes.remove(at: index).color
            } else {
                column = lanes.count
                color = nextColor
                nextColor += 1
            }
            var insertion = column
            for (index, parent) in commit.parents.enumerated() {
                guard !lanes.contains(where: { $0.id == parent }) else { continue }
                let parentColor = index == 0 ? color : nextColor
                if index != 0 { nextColor += 1 }
                lanes.insert(.init(id: parent, color: parentColor), at: insertion)
                insertion += 1
            }
            let parents = commit.parents.compactMap { parent -> GraphRow.Edge? in
                guard let target = lanes.firstIndex(where: { $0.id == parent }) else { return nil }
                return .init(from: column, to: target, color: lanes[target].color)
            }
            let incoming = before.enumerated().map { index, lane in
                GraphRow.Edge(from: index, to: index, color: lane.color)
            }
            let continuing = before.enumerated().compactMap { index, lane -> GraphRow.Edge? in
                guard lane.id != commit.id,
                      let target = lanes.firstIndex(where: { $0.id == lane.id }) else { return nil }
                return .init(from: index, to: target, color: lane.color)
            }
            return .init(lane: column, color: color, incoming: incoming, outgoing: continuing + parents)
        }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let interactiveReads = readQueue("interactive", qos: .userInitiated)
    private static let backgroundReads = readQueue("background", qos: .utility)
    private static let outputLimit = 8 * 1024 * 1024
    static let pageSize = 200
    static let timing = OSSignposter(subsystem: "dev.royy.jat", category: "GitPerformance")

    private static func readQueue(_ name: String, qos: QualityOfService) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "dev.royy.jat.git." + name
        queue.qualityOfService = qos
        queue.maxConcurrentOperationCount = 2
        return queue
    }

    private final class ReadCancellation: Sendable {
        private struct State {
            var cancelled = false
            var wake: (@Sendable () -> Void)?
        }
        private let state = OSAllocatedUnfairLock(initialState: State())

        var isCancelled: Bool { state.withLock { $0.cancelled } }

        func setWake(_ wake: (@Sendable () -> Void)?) {
            let cancelled = state.withLock {
                $0.wake = wake
                return $0.cancelled
            }
            if cancelled { wake?() }
        }

        func cancel() {
            let wake = state.withLock {
                $0.cancelled = true
                return $0.wake
            }
            wake?()
        }
    }

    @TaskLocal private static var readCancellation: ReadCancellation?

    static func checkReadCancellation() throws {
        if readCancellation?.isCancelled == true { throw CancellationError() }
    }

    static func run<T: Sendable>(background: Bool = false, _ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let cancellation = ReadCancellation()
        let queue = background ? backgroundReads : interactiveReads
        let result: T = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    let result = Result {
                        try $readCancellation.withValue(cancellation) {
                            try checkReadCancellation()
                            return try operation()
                        }
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    static func git(_ arguments: [String], in path: String, readOnly: Bool = true) throws -> Data {
        let result = try command(arguments, in: path, readOnly: readOnly)
        try checkReadCancellation()
        guard result.succeeded else {
            throw Failure(message: result.failureText)
        }
        guard !result.stdoutTruncated else { throw Failure(message: "Git output is too large to display.") }
        return result.stdout
    }

    static func command(
        _ arguments: [String], in path: String, readOnly: Bool,
        timeout: Double = 60, outputLimit: Int = Self.outputLimit, askPass: TerminalGitAskPass? = nil,
        input: FileHandle? = nil
    ) throws -> CommandResult {
        let interval = JatPerformance.begin("Git subprocess")
        defer { JatPerformance.end("Git subprocess", interval) }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else {
            throw Failure(message: "Git is unavailable. Install Apple’s Command Line Tools to use Jat Git.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = URL(fileURLWithPath: path, isDirectory: true)
        var options = ["--no-pager", "--literal-pathspecs", "-c", "color.ui=false"]
        if readOnly { options += ["-c", "core.fsmonitor=false"] }
        process.arguments = options + arguments
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys.filter({ $0.hasPrefix("GIT_") && $0 != "GIT_CONFIG_GLOBAL" }) {
            environment.removeValue(forKey: key)
        }
        environment["LC_ALL"] = "C"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        if let askPass {
            environment.merge(askPass.environment) { _, value in value }
        }
        if readOnly { environment["GIT_OPTIONAL_LOCKS"] = "0" }
        process.environment = environment
        process.standardInput = input ?? FileHandle.nullDevice
        let pipes = [Pipe(), Pipe()]
        process.standardOutput = pipes[0]
        process.standardError = pipes[1]
        let started = Date()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        let wake = Pipe()
        let status = OSAllocatedUnfairLock<Int32?>(initialState: nil)
        let signal: @Sendable () -> Void = {
            var byte: UInt8 = 1
            while Darwin.write(wake.fileHandleForWriting.fileDescriptor, &byte, 1) < 0 && errno == EINTR {}
        }
        process.terminationHandler = { process in
            status.withLock { $0 = process.terminationStatus }
            signal()
        }
        try checkReadCancellation()
        try process.run()
        let pid = process.processIdentifier
        let isolatedGroup = getpgid(pid) == pid && getpgrp() != pid
        let target = isolatedGroup ? -pid : pid
        readCancellation?.setWake(signal)
        askPass?.setCancellationWake(signal)
        defer {
            readCancellation?.setWake(nil)
            askPass?.setCancellationWake(nil)
        }

        let readers = pipes.map(\.fileHandleForReading)
        defer { for reader in readers { try? reader.close() } }
        var pollers = readers.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        pollers.append(pollfd(fd: wake.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0))
        var streams = [Data(), Data()]
        var truncated = [false, false]
        let limits = [outputLimit, 64 * 1024]
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var timedOut = false
        var cancelled = false

        while status.withLock({ $0 == nil }) || pollers.prefix(2).contains(where: { $0.fd >= 0 }) {
            cancelled = askPass?.isCancelled == true || readCancellation?.isCancelled == true
            let remainingTime = clock.now.duration(to: deadline)
            if cancelled || remainingTime <= .zero {
                timedOut = !cancelled
                if isolatedGroup || status.withLock({ $0 == nil }) {
                    _ = Darwin.kill(target, SIGTERM)
                    let grace = clock.now.advanced(by: .milliseconds(500))
                    while (isolatedGroup ? Darwin.kill(target, 0) == 0 : status.withLock({ $0 == nil })),
                          clock.now < grace { Thread.sleep(forTimeInterval: 0.02) }
                    if isolatedGroup || status.withLock({ $0 == nil }) { _ = Darwin.kill(target, SIGKILL) }
                }
                break
            }
            let time = remainingTime.components
            let milliseconds = Int32(clamping: time.seconds * 1_000 + time.attoseconds / 1_000_000_000_000_000 + 1)
            let ready = pollers.withUnsafeMutableBufferPointer { Darwin.poll($0.baseAddress, nfds_t($0.count), milliseconds) }
            if ready < 0, errno == EINTR { continue }
            if ready < 0 {
                if isolatedGroup || status.withLock({ $0 == nil }) { _ = Darwin.kill(target, SIGKILL) }
                if status.withLock({ $0 == nil }) { process.waitUntilExit() }
                throw Failure(message: "Jat couldn’t read Git output. Check the repository before retrying.")
            }
            if pollers[2].revents & Int16(POLLIN) != 0 {
                _ = buffer.withUnsafeMutableBytes { Darwin.read(pollers[2].fd, $0.baseAddress, $0.count) }
            }
            for index in 0..<2 where pollers[index].revents != 0 {
                let fd = pollers[index].fd
                let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    pollers[index].fd = -1
                    continue
                }
                let remaining = limits[index] - streams[index].count
                if index == 1 && count > remaining {
                    streams[index].removeFirst(count - remaining)
                    streams[index].append(contentsOf: buffer.prefix(count))
                } else {
                    streams[index].append(contentsOf: buffer.prefix(min(count, remaining)))
                }
                truncated[index] = truncated[index] || count > remaining
            }
        }
        let exitStatus: Int32
        if let completed = status.withLock({ $0 }) {
            exitStatus = completed
        } else {
            process.waitUntilExit()
            exitStatus = process.terminationStatus
        }
        return CommandResult(started: started, duration: Date().timeIntervalSince(started),
                             status: exitStatus, timedOut: timedOut,
                             stdout: askPass?.scrub(streams[0]) ?? streams[0],
                             stderr: askPass?.scrub(streams[1]) ?? streams[1],
                             stdoutTruncated: truncated[0], stderrTruncated: truncated[1],
                             cancelled: cancelled || askPass?.isCancelled == true)
    }

    static func resolve(_ directory: String) throws -> String? {
        guard directory.hasPrefix("/") else { return nil }
        do {
            let data = try git(["rev-parse", "--show-toplevel"], in: directory)
            var path = String(decoding: data, as: UTF8.self)
            if path.hasSuffix("\n") { path.removeLast() }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        } catch let error as Failure where error.message.contains("not a git repository") {
            return nil
        }
    }

    private static func records(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    static func context(_ root: String) throws -> Context {
        let fields = try records(git(["worktree", "list", "--porcelain", "-z"], in: root))
        var worktrees: [Worktree] = []
        var index = 0
        while index < fields.count {
            let record = fields[index...].prefix { !$0.isEmpty }
            index += record.count + 1
            guard let first = record.first, first.hasPrefix("worktree ") else { continue }
            let path = URL(fileURLWithPath: String(first.dropFirst("worktree ".count)))
                .resolvingSymlinksInPath().path
            let branchPrefix = "branch refs/heads/"
            let branch = record.first { $0.hasPrefix(branchPrefix) }.map { String($0.dropFirst(branchPrefix.count)) }
            worktrees.append(.init(path: path, branch: branch, bare: record.contains("bare"),
                                   prunable: record.contains { $0 == "prunable" || $0.hasPrefix("prunable ") }))
        }
        let repository = worktrees.first?.path ?? root
        let branches = try git(["for-each-ref", "--format=%(refname:lstrip=2)", "refs/heads"], in: root)
        let remotes = try git(["remote"], in: root)
        return .init(repository: repository, worktrees: worktrees,
                     branches: String(decoding: branches, as: UTF8.self).split(separator: "\n").map(String.init),
                     remotes: String(decoding: remotes, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    static func parseStatus(_ data: Data) -> Snapshot {
        let fields = records(data)
        var snapshot = Snapshot()
        var index = 0
        while index < fields.count {
            let record = fields[index]
            index += 1
            if record.hasPrefix("# branch.head ") {
                snapshot.branch = String(record.dropFirst(14))
                continue
            }
            if record.hasPrefix("# branch.oid ") {
                let head = String(record.dropFirst(13))
                snapshot.head = head == "(initial)" ? nil : head
                continue
            }
            if record.hasPrefix("# branch.upstream ") {
                snapshot.upstream = String(record.dropFirst(18))
                continue
            }
            if record.hasPrefix("# branch.ab ") {
                let counts = record.dropFirst(12).split(separator: " ")
                if counts.count == 2 {
                    snapshot.ahead = Int(counts[0].dropFirst())
                    snapshot.behind = Int(counts[1].dropFirst())
                }
                continue
            }
            if record.hasPrefix("? ") {
                snapshot.changes.append(.init(id: .init(path: String(record.dropFirst(2)), staged: false),
                                              status: "?", previousPath: nil))
                continue
            }
            let count: Int
            switch record.first {
            case "1": count = 8
            case "2": count = 9
            case "u": count = 10
            default: continue
            }
            let parts = record.split(separator: " ", maxSplits: count)
            guard parts.count == count + 1, parts[1].count == 2 else { continue }
            let path = String(parts[count])
            let previous = record.first == "2" && index < fields.count ? fields[index] : nil
            if previous != nil { index += 1 }
            for (column, status) in parts[1].enumerated() where status != "." {
                if record.first == "u" && column == 0 { continue }
                snapshot.changes.append(.init(id: .init(path: path, staged: column == 0),
                                              status: record.first == "u" ? "U" : status,
                                              previousPath: column == 0 || status == "R" ? previous : nil))
            }
        }
        return snapshot
    }

    private static func counts(_ data: Data) -> [String: LineCounts] {
        let fields = records(data)
        var result: [String: LineCounts] = [:]
        var index = 0
        while index < fields.count {
            let parts = fields[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            index += 1
            guard parts.count == 3 else { continue }
            let path: String
            if parts[2].isEmpty {
                guard index + 1 < fields.count else { break }
                path = fields[index + 1]
                index += 2
            } else {
                path = String(parts[2])
            }
            if let additions = Int(parts[0]), let deletions = Int(parts[1]) {
                result[path] = .init(additions: additions, deletions: deletions)
            }
        }
        return result
    }

    static func snapshot(_ path: String) throws -> Snapshot {
        try withLineCounts(status(path), in: path)
    }

    static func status(_ path: String) throws -> Snapshot {
        let interval = JatPerformance.begin("Git status")
        defer { JatPerformance.end("Git status", interval) }
        var result = try parseStatus(git(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: path))
        result.operation = try operationState(in: path)
        return result
    }

    static func withLineCounts(_ snapshot: Snapshot, in path: String) throws -> Snapshot {
        var result = snapshot
        let diff = ["diff", "--no-ext-diff", "--no-textconv", "--numstat", "-z"]
        let unstaged = result.changes.contains { !$0.staged && $0.status != "?" }
            ? try counts(git(diff, in: path)) : [:]
        let staged = result.changes.contains(where: \.staged) ? try counts(git(diff + ["--cached"], in: path)) : [:]
        for index in result.changes.indices {
            let row = result.changes[index]
            result.changes[index].counts = (row.staged ? staged : unstaged)[row.path]
        }
        return result
    }

    static func refs(_ path: String, head: String?) throws -> [Ref] {
        let data = try git([
            "for-each-ref", "--format=%(objectname)%00%(objecttype)%00%(*objectname)%00%(*objecttype)%00%(refname:short)",
            "refs/heads", "refs/remotes", "refs/tags",
        ], in: path)
        var refs = head.map { [Ref(id: $0, name: "HEAD")] } ?? []
        for record in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let fields = record.split(separator: "\0", omittingEmptySubsequences: false)
            guard fields.count == 5 else { continue }
            if fields[1] == "commit" {
                refs.append(.init(id: String(fields[0]), name: String(fields[4])))
            } else if fields[3] == "commit" {
                refs.append(.init(id: String(fields[2]), name: String(fields[4])))
            }
        }
        return refs
    }

    static func history(_ path: String, refs: [Ref], offset: Int) throws -> [Commit] {
        let ids = Array(Set(refs.map(\.id))).sorted()
        guard !ids.isEmpty else { return [] }
        let fields = try records(git([
            "log", "--topo-order", "-z", "--skip=\(offset)", "--max-count=\(pageSize + 1)",
            "--format=%H%x00%P%x00%ct%x00%an%x00%s",
        ] + ids + ["--"], in: path))
        return stride(from: 0, to: fields.count - 4, by: 5).compactMap { index in
            guard let timestamp = TimeInterval(fields[index + 2]) else { return nil }
            return .init(id: fields[index], parents: fields[index + 1].split(separator: " ").map(String.init),
                         subject: fields[index + 4], author: fields[index + 3],
                         date: Date(timeIntervalSince1970: timestamp))
        }
    }

    static func changeDiff(_ item: Change, in root: String) throws -> String {
        if item.status == "?" {
            let file = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(item.path)
            let resolved = file.resolvingSymlinksInPath()
            guard resolved.path == file.path,
                  try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                return "This untracked item does not have a text preview."
            }
            let handle = try FileHandle(forReadingFrom: resolved)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: outputLimit + 1) ?? Data()
            guard data.count <= outputLimit, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                return "Binary or oversized file."
            }
            var lines = text.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            return lines.map { "+\($0)" }.joined(separator: "\n")
        }
        let args = ["diff"] + patchOptions + (item.staged ? ["--cached"] : [])
        let paths = [item.path] + (item.previousPath.map { [$0] } ?? [])
        return String(decoding: try git(args + ["--"] + paths, in: root), as: UTF8.self)
    }

    static func commitFiles(_ commit: Commit, in root: String) throws -> [String] {
        let range = commit.parents.first.map { [$0, commit.id] } ?? ["--root", commit.id]
        let command = commit.parents.isEmpty ? ["diff-tree", "--no-commit-id", "-r"] : ["diff"]
        return records(try git(command + ["--name-only", "-z", "--no-renames"] + range + ["--"], in: root))
            .filter { !$0.isEmpty }
    }

    static func commitDiff(_ commit: Commit, in root: String, path: String?) throws -> String {
        let range = commit.parents.first.map { [$0, commit.id] } ?? ["--root", commit.id]
        let command = commit.parents.isEmpty ? ["diff-tree", "--no-commit-id", "-r", "-p"] : ["diff"]
        return String(decoding: try git(command + patchOptions + range + ["--"] + (path.map { [$0] } ?? []), in: root),
                      as: UTF8.self)
    }
}

extension TerminalGit {
    static func stagedPatch(in root: String) throws -> Data {
        try git(["diff", "--cached", "--patch", "--no-color", "--no-ext-diff", "--no-textconv",
                 "--ignore-submodules=none", "--submodule=short", "--"], in: root)
    }

    private static let patchOptions = [
        "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/",
        "--output-indicator-new=+", "--output-indicator-old=-", "--output-indicator-context= ", "-M",
    ]

    struct ChangedFile: Identifiable {
        let path: String
        let previousPath: String?
        let additions: Int?
        let deletions: Int?
        var id: String { path }
        var isBinary: Bool { additions == nil || deletions == nil }
    }

    struct CommitDetails {
        let email: String
        let message: String
        let date: Date
        let files: [ChangedFile]
        let remoteURL: URL?
    }

    static func details(_ commit: Commit, in root: String) throws -> CommitDetails {
        let metadata = try records(git(["show", "-s", "--format=%ae%x00%at%x00%B", commit.id, "--"], in: root))
        let range = commit.parents.first.map { [$0, commit.id] } ?? ["--root", commit.id]
        let command = commit.parents.isEmpty ? ["diff-tree", "--no-commit-id", "-r"] : ["diff"]
        let fields = try records(git(command + ["--numstat", "-z", "-M", "--no-ext-diff", "--no-textconv"] + range + ["--"], in: root))
        var files: [ChangedFile] = []
        var index = 0
        while index < fields.count {
            let fieldsForFile = fields[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            index += 1
            guard fieldsForFile.count == 3 else { continue }
            var path = String(fieldsForFile[2])
            var previousPath: String?
            if path.isEmpty {
                guard index + 1 < fields.count else { break }
                previousPath = fields[index]
                path = fields[index + 1]
                index += 2
            }
            files.append(.init(path: path, previousPath: previousPath,
                               additions: Int(fieldsForFile[0]), deletions: Int(fieldsForFile[1])))
        }
        let remote = (try? git(["config", "--get", "remote.origin.url"], in: root))
            .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        return .init(email: metadata.first ?? "",
                     message: metadata.dropFirst(2).first?.trimmingCharacters(in: .newlines) ?? commit.subject,
                     date: metadata.dropFirst().first.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? commit.date,
                     files: files, remoteURL: remote.flatMap { commitURL(remote: $0, id: commit.id) })
    }

    static func commitURL(remote: String, id: String) -> URL? {
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        var components: URLComponents?
        if remote.contains("://") {
            components = URLComponents(string: remote)
        } else if let colon = remote.firstIndex(of: ":"), let at = remote[..<colon].lastIndex(of: "@") {
            components = URLComponents(string: "ssh://" + remote[remote.index(after: at)..<colon] + "/" + remote[remote.index(after: colon)...])
        }
        guard let source = components, let host = source.host?.lowercased() else { return nil }
        var path = source.path.split(separator: "/").map(String.init)
        guard path.count >= 2 else { return nil }
        if path[path.count - 1].hasSuffix(".git") { path[path.count - 1].removeLast(4) }
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        var result = URLComponents()
        result.scheme = "https"
        result.host = host
        switch host {
        case "github.com", "dev.azure.com": break
        case "gitlab.com": path.append("-")
        case "ssh.dev.azure.com":
            guard path.count == 4, path[0] == "v3" else { return nil }
            result.host = "dev.azure.com"
            path = [path[1], path[2], "_git", path[3]]
        default:
            guard host.hasSuffix(".visualstudio.com") else { return nil }
        }
        result.path = "/" + (path + ["commit", id]).joined(separator: "/")
        return result.url
    }
}
