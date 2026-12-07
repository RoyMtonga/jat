import Foundation
import os

extension TerminalGit {
    struct CommandResult: Sendable {
        let started: Date
        let duration: TimeInterval
        let status: Int32
        let timedOut: Bool
        let stdout: Data
        let stderr: Data
        let stdoutTruncated: Bool
        let stderrTruncated: Bool
        var cancelled = false

        var succeeded: Bool { status == 0 && !timedOut && !cancelled }

        var failureText: String {
            if timedOut { return "Git timed out. Check the repository before retrying." }
            let detail = Self.redact(String(decoding: stderr, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "Git exited with status \(status)." : detail
        }

        static func redact(_ string: String) -> String {
            // Git and its helpers can echo authenticated remote URLs or HTTP headers.
            string
                .replacingOccurrences(of: #"(?i)([a-z][a-z0-9+.-]*://)[^\s/]+@"#,
                                      with: "$1[redacted]@", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)([a-z][a-z0-9+.-]*://[^\s?#]+)\?[^\s#]*"#,
                                      with: "$1?[redacted]", options: .regularExpression)
                .replacingOccurrences(of: #"(?im)((?:proxy-)?authorization|(?:set-)?cookie)\s*:[^\r\n]*"#,
                                      with: "$1: [redacted]", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\b(password|passwd|token|secret|api[_-]?key)\s*=\s*[^\s&;]+"#,
                                      with: "$1=[redacted]", options: .regularExpression)
                .replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#,
                                      with: "", options: .regularExpression)
        }
    }

    enum OperationKind: String, Sendable {
        case merge, rebase
        case cherryPick = "cherry-pick"

        var title: String {
            switch self {
            case .merge: "Merge"
            case .rebase: "Rebase"
            case .cherryPick: "Cherry-pick"
            }
        }
    }

    struct OperationState: Equatable, Sendable {
        let kind: OperationKind
        let marker: String
        let identity: String?
    }

    static func operationState(in root: String) throws -> OperationState? {
        let gitDir = try git(["rev-parse", "--absolute-git-dir"], in: root)
        let directory = URL(fileURLWithPath: String(decoding: gitDir, as: UTF8.self).dropLastIfNewline,
                            isDirectory: true)
        let markers: [(String, OperationKind, String)] = [
            ("rebase-merge", .rebase, "rebase-merge/orig-head"),
            ("rebase-apply", .rebase, "rebase-apply/orig-head"),
            ("MERGE_HEAD", .merge, "MERGE_HEAD"),
            ("CHERRY_PICK_HEAD", .cherryPick, "CHERRY_PICK_HEAD"),
            ("sequencer", .cherryPick, "sequencer/head"),
        ]
        for (marker, kind, identityPath) in markers {
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(marker).path) else { continue }
            if marker == "rebase-apply",
               FileManager.default.fileExists(atPath: directory.appendingPathComponent("rebase-apply/applying").path) {
                continue // git am uses this directory as well.
            }
            if marker == "sequencer" {
                // Revert also uses the sequencer. Expose recovery only for cherry-picks.
                let todo = try? String(contentsOf: directory.appendingPathComponent("sequencer/todo"), encoding: .utf8)
                guard todo?.split(separator: "\n").contains(where: { $0.hasPrefix("pick ") }) == true else { continue }
            }
            let identity = try? String(contentsOf: directory.appendingPathComponent(identityPath), encoding: .utf8)
            return OperationState(kind: kind, marker: marker, identity: identity)
        }
        return nil
    }

    struct PushTarget: Equatable, Sendable {
        let remote: String
        let branchRef: String
        let localBranch: String
        let localHead: String
        let expectedRemoteHead: String?

        var branch: String { String(branchRef.dropFirst("refs/heads/".count)) }
    }

    static func forcePushTarget(in root: String) throws -> PushTarget? {
        func read(_ args: [String]) -> String? {
            guard let data = try? git(args, in: root) else { return nil }
            let value = String(decoding: data, as: UTF8.self).dropLastIfNewline
            return value.isEmpty ? nil : value
        }
        guard let localBranch = read(["symbolic-ref", "--quiet", "HEAD"]),
              let localHead = read(["rev-parse", "--verify", "HEAD"]),
              let remote = read(["for-each-ref", "--format=%(upstream:remotename)", "--", localBranch]),
              remote != ".", !remote.hasPrefix("-"),
              let remoteRef = read(["for-each-ref", "--format=%(upstream:remoteref)", "--", localBranch]),
              remoteRef.hasPrefix("refs/heads/"),
              let upstream = read(["rev-parse", "--symbolic-full-name", "@{upstream}"]),
              let lease = read(["rev-parse", "--verify", upstream]) else { return nil }
        return PushTarget(remote: remote, branchRef: remoteRef, localBranch: localBranch,
                          localHead: localHead, expectedRemoteHead: lease)
    }

    private struct WriteQueue {
        let queue: DispatchQueue
        var users: Int
    }
    private static let writeQueues = OSAllocatedUnfairLock(initialState: [String: WriteQueue]())

    static func runWrite<T: Sendable>(in root: String, _ action: @escaping @Sendable () throws -> T) async throws -> T {
        let key = try await run {
            let data = try git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root)
            return URL(fileURLWithPath: String(decoding: data, as: UTF8.self).dropLastIfNewline)
                .resolvingSymlinksInPath().path
        }
        let queue = writeQueues.withLock { queues in
            var item = queues[key] ?? WriteQueue(queue: DispatchQueue(label: "dev.royy.jat.git.write", qos: .userInitiated),
                                                users: 0)
            item.users += 1
            queues[key] = item
            return item.queue
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let result = Result(catching: action)
                writeQueues.withLock { queues in
                    guard var item = queues[key] else { return }
                    item.users -= 1
                    queues[key] = item.users == 0 ? nil : item
                }
                continuation.resume(with: result)
            }
        }
    }
}

private extension String {
    var dropLastIfNewline: String { hasSuffix("\n") ? String(dropLast()) : self }
}
