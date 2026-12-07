import SwiftUI

struct TerminalGitNotice: Equatable {
    enum Recovery: Equatable {
        case terminal, changes, rebase, publish, fetch, retryFetch
    }

    let message: String
    let recovery: Recovery?
    let failed: Bool

    init(_ message: String, recovery: Recovery? = nil, failed: Bool = true) {
        self.message = message
        self.recovery = recovery
        self.failed = failed
    }

    static func failure(
        action: String, result: TerminalGit.CommandResult, snapshot: TerminalGit.Snapshot?
    ) -> Self {
        if result.timedOut {
            return .init("\(action) timed out. Review the repository before retrying.", recovery: .terminal)
        }

        let diagnostic = (String(decoding: result.stderr, as: UTF8.self) + "\n"
                          + String(decoding: result.stdout, as: UTF8.self)).lowercased()
        func matches(_ fragments: String...) -> Bool { fragments.contains { diagnostic.contains($0) } }

        if let snapshot, let operation = snapshot.operation, !snapshot.conflicts.isEmpty {
            return .init("\(operation.kind.title) paused with \(snapshot.conflicts.count) conflicted files.", recovery: .changes)
        }
        if action == "Pull", matches("not possible to fast-forward", "cannot fast-forward") {
            if let ahead = snapshot?.ahead, let behind = snapshot?.behind, ahead > 0, behind > 0 {
                let canRebase = snapshot?.operation == nil && snapshot?.changes.allSatisfy { $0.status == "?" } == true
                return .init("Fetch completed. Pull stopped because the branch is \(ahead) ahead and \(behind) behind.",
                             recovery: canRebase ? .rebase : .changes)
            }
            return .init("Pull stopped because the branch can’t fast-forward.", recovery: .terminal)
        }
        if matches("would be overwritten", "you have unstaged changes", "index contains uncommitted changes",
                   "commit your changes or stash", "local changes to the following files") {
            return .init("\(action) is blocked by local changes.", recovery: .changes)
        }
        if matches("has no upstream branch", "no tracking information for the current branch") {
            let isPush = action == "Push"
            return .init("\(action) needs an upstream branch.", recovery: isPush ? .publish : .terminal)
        }
        if matches("stale info", "non-fast-forward", "(fetch first)") {
            return .init("Push was rejected because the remote branch changed. Fetch to review it.", recovery: .fetch)
        }
        if matches("host key verification failed", "remote host identification has changed") {
            return .init("Git couldn’t verify the SSH host. Review the connection in a terminal.", recovery: .terminal)
        }
        if matches("authentication failed", "could not read username", "could not read password",
                   "permission denied (publickey", "terminal prompts disabled", "invalid username or token") {
            return .init("Git couldn’t sign in to the remote. Authenticate in a terminal and retry.", recovery: .terminal)
        }
        if matches("requested url returned error: 403", "access denied", "write access to repository not granted") {
            return .init("The remote denied access. Check the account and repository permissions.", recovery: .terminal)
        }
        if matches("could not resolve host", "could not resolve hostname", "connection timed out",
                   "failed to connect", "connection reset", "network is unreachable") {
            return .init("Git couldn’t reach the remote. Check your connection.",
                         recovery: action == "Fetch" ? .retryFetch : .terminal)
        }
        if matches("author identity unknown", "please tell me who you are", "empty ident name") {
            return .init("Git needs an author name and email to commit.", recovery: .terminal)
        }
        if matches("failed to sign", "gpg failed", "signing failed", "failed to write commit object") {
            return .init("Git couldn’t create a signed commit. Check your signing setup.", recovery: .terminal)
        }
        if matches("index.lock", "another git process") {
            return .init("Git couldn’t lock the index. Wait for the other Git operation to finish.", recovery: .terminal)
        }
        if matches("dubious ownership", "safe.directory") {
            return .init("Git doesn’t trust this repository’s ownership. Review it in a terminal.", recovery: .terminal)
        }
        if matches("remote rejected", "protected branch", "pre-receive hook declined") {
            return .init("The remote rejected the push. Git Output has the server’s response.")
        }
        if matches("hook declined", "pre-commit", "commit-msg hook") {
            return .init("\(action) was rejected by a Git hook. Git Output has its message.")
        }
        if action.hasPrefix("Continue"), matches("editor", "cannot run") {
            return .init("Git needs an interactive editor to continue.", recovery: .terminal)
        }
        return .init("\(action) failed. See Git Output for details.")
    }
}

@MainActor
final class TerminalGitOutput: ObservableObject {
    static let shared = TerminalGitOutput()

    struct Entry: Identifiable {
        let id = UUID()
        let action: String
        let target: String
        let command: String
        let start = Date()
        var status = "Running"
        var stdout = ""
        var stderr = ""
    }

    @Published private(set) var repositories: [String: [Entry]] = [:]

    func start(action: String, target: String, root: String, arguments: [String]) -> UUID {
        // The output is for troubleshooting. Keep commit messages out of the command header.
        var args = arguments
        if args.first == "commit", let index = args.firstIndex(of: "-m"), args.indices.contains(index + 1) {
            args[index + 1] = "[message]"
        }
        let entry = Entry(action: action, target: TerminalGit.CommandResult.redact(target),
                          command: TerminalGit.CommandResult.redact((["git"] + args).joined(separator: " ")))
        repositories[root] = Array(([entry] + (repositories[root] ?? [])).prefix(30))
        return entry.id
    }

    func finish(_ id: UUID, in root: String, result: TerminalGit.CommandResult?, error: String? = nil) {
        guard var entries = repositories[root], let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let duration = result?.duration ?? Date().timeIntervalSince(entries[index].start)
        let elapsed = duration.formatted(.number.precision(.fractionLength(1)))
        if let result {
            let status = result.cancelled ? "Canceled" : (result.timedOut ? "Timed out" : "Exit \(result.status)")
            entries[index].status = "\(status) · \(elapsed) s"
            let stdout = String(decoding: result.stdout, as: UTF8.self)
            let stderr = String(decoding: result.stderr, as: UTF8.self)
            entries[index].stdout = TerminalGit.CommandResult.redact(stdout) + (result.stdoutTruncated ? "\n[Output truncated]" : "")
            entries[index].stderr = (result.stderrTruncated ? "[Earlier output truncated]\n" : "")
                + TerminalGit.CommandResult.redact(stderr)
        } else {
            entries[index].status = "Failed · \(elapsed) s"
            entries[index].stderr = TerminalGit.CommandResult.redact(error ?? "Git could not start.")
        }
        repositories[root] = entries
    }
}

struct TerminalGitOutputView: View {
    @ObservedObject private var output = TerminalGitOutput.shared
    let root: String
    let close: () -> Void

    private var entries: [TerminalGitOutput.Entry] { output.repositories[root] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: close) { Image(systemName: "xmark") }
                    .accessibilityLabel("Close Git Output")
                    .help("Close Git Output")
                Text("Git Output").font(.headline)
                let name = URL(fileURLWithPath: root).lastPathComponent
                Text(name).foregroundStyle(.secondary)
                Spacer()
                Button("Copy Output", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entries.map(description).joined(separator: "\n\n"), forType: .string)
                }
                .disabled(entries.isEmpty)
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if entries.isEmpty { Text("No Git commands have run in this repository yet.").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(entry.action) · \(entry.status)").font(.headline)
                            Text("\(entry.target) · \(entry.start.formatted())").foregroundStyle(.secondary)
                            Text(entry.command).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                            if !entry.stdout.isEmpty { Text(entry.stdout).font(.system(.callout, design: .monospaced)) }
                            if !entry.stderr.isEmpty { Text(entry.stderr).font(.system(.callout, design: .monospaced)) }
                        }
                        .textSelection(.enabled)
                        Divider()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
    }

    private func description(_ entry: TerminalGitOutput.Entry) -> String {
        ([entry.start.formatted(), entry.action, entry.target, entry.status, entry.command] +
         (entry.stdout.isEmpty ? [] : ["stdout", entry.stdout]) +
         (entry.stderr.isEmpty ? [] : ["stderr", entry.stderr])).joined(separator: "\n")
    }
}

struct GitInlineRetry: View {
    let message: String
    let details: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(message).font(.callout.weight(.medium))
            DisclosureGroup("Details") {
                Text(TerminalGit.CommandResult.redact(details)).textSelection(.enabled)
            }
            Button("Retry", action: retry)
        }
        .font(.caption)
        .controlSize(.small)
    }
}
