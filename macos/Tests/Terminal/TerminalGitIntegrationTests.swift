import Foundation
import Testing
@testable import Ghostty

@Test func gitRoundTrip() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ args: String...) throws -> Data {
        try TerminalGit.git(args, in: root.path, readOnly: false)
    }

    _ = try git("init", "-b", "main")
    _ = try git("config", "user.name", "Jat Test")
    _ = try git("config", "user.email", "jat@example.invalid")
    _ = try git("config", "commit.gpgsign", "false")
    let file = root.appendingPathComponent("-test file")
    try "first\n".write(to: file, atomically: true, encoding: .utf8)
    let initial = try TerminalGit.snapshot(root.path)
    #expect(initial.changes.first?.status == "?")
    let addition = try TerminalGit.changeDiff(try #require(initial.changes.first), in: root.path)
    #expect(addition.contains("+first"))
    _ = try git("add", "-A", "--", "-test file")
    _ = try git("rm", "--cached", "-r", "-f", "--", ".")
    _ = try git("add", "-A", "--", "-test file")
    _ = try git("commit", "-m", "Initial")
    try "second\n".write(to: file, atomically: true, encoding: .utf8)
    _ = try git("add", "--", "-test file")
    try "third\n".write(to: file, atomically: true, encoding: .utf8)
    let pending = try TerminalGit.snapshot(root.path)
    let quick = try TerminalGit.status(root.path)
    #expect(quick.changes.allSatisfy { $0.counts == nil })
    #expect(try TerminalGit.withLineCounts(quick, in: root.path) == pending)
    #expect(pending.changes.map(\.staged) == [true, false])
    #expect(pending.changes.allSatisfy { $0.counts == .init(additions: 1, deletions: 1) })
    _ = try git("commit", "-m", "Second")
    let committed = try TerminalGit.snapshot(root.path)
    #expect(committed.changes.map(\.staged) == [false])
    let refs = try TerminalGit.refs(root.path, head: committed.head)
    let commits = try TerminalGit.history(root.path, refs: refs, offset: 0)
    #expect(commits.map(\.subject) == ["Second", "Initial"])
    let first = try #require(commits.last)
    let files = try TerminalGit.commitFiles(first, in: root.path)
    #expect(files == ["-test file"])
    let patch = try TerminalGit.commitDiff(first, in: root.path, path: "-test file")
    #expect(patch.contains("+first"))

    let linked = root.appendingPathComponent("linked worktree")
    _ = try git("worktree", "add", "-b", "review", linked.path)
    _ = try git("branch", "preview")
    let context = try TerminalGit.context(linked.path)
    #expect(context.repository == root.resolvingSymlinksInPath().path)
    #expect(context.worktrees.map(\.branch) == ["main", "review"])
    #expect(context.branches == ["main", "preview", "review"])
    _ = try TerminalGit.git(["switch", "--no-guess", "--no-overwrite-ignore", "--", "preview"],
                            in: linked.path, readOnly: false)
    #expect(try TerminalGit.snapshot(linked.path).branch == "preview")
}

@Test func highlightsMultipleGitBlobsWithinOneFileBatch() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ args: String...) throws {
        _ = try TerminalGit.git(args, in: root.path, readOnly: false)
    }

    try git("init", "-b", "main")
    try git("config", "user.name", "Jat Test")
    try git("config", "user.email", "jat@example.invalid")
    try git("config", "commit.gpgsign", "false")
    let paths = ["main file.ts", "line\nbreak.ts"]
    for path in paths {
        try "const value = 12\n".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    try git("add", ".")
    try git("commit", "-m", "Initial")
    for path in paths {
        try "const value = 34\n".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    try git("add", ".")
    let raw = String(decoding: try TerminalGit.stagedPatch(in: root.path), as: UTF8.self)
    let patch = TerminalGitPatch(raw)
    let source = TerminalGit.HighlightSource(before: "HEAD", after: "", workingTree: false)
    let highlighted = try TerminalGit.highlightFiles(patch.files, source: source, in: root.path)
    #expect(highlighted.count == 2)
    for file in highlighted {
        let lines = try #require(file.hunks.first?.lines)
        #expect(lines.contains { !$0.oldTokens.isEmpty })
        #expect(lines.contains { !$0.tokens.isEmpty })
    }
}

@MainActor
@Test func gitWorkspaceRestoresCachedStatusAndTracksBranchSwitches() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    for (directory, branch) in [(first, "main"), (second, "other")] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        _ = try TerminalGit.git(["init", "-b", branch], in: directory.path, readOnly: false)
    }
    _ = try TerminalGit.git(["-c", "user.name=Jat Test", "-c", "user.email=jat@example.invalid",
                             "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "Initial"],
                             in: first.path, readOnly: false)
    _ = try TerminalGit.git(["branch", "review"], in: first.path, readOnly: false)

    let workspace = TerminalGitWorkspace()
    await workspace.follow(first.path, pinned: nil)
    await workspace.refresh(history: true)
    #expect(workspace.snapshot.branch == "main")
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while (workspace.context == nil || workspace.branchCommits.isEmpty), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(workspace.context?.branches.contains("review") == true)
    try #require(workspace.branchCommits.count == 1)

    await workspace.switchBranch("review")
    #expect(workspace.snapshot.branch == "review")
    #expect(!workspace.busy)
    let switchedDeadline = ContinuousClock.now.advanced(by: .seconds(4))
    while workspace.branchCommits.isEmpty, ContinuousClock.now < switchedDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(workspace.branchCommits.count == 1)
    await workspace.follow(second.path, pinned: nil)
    await workspace.refresh(history: true)
    #expect(workspace.snapshot.branch == "other")
    #expect(workspace.branchCommits.isEmpty)
    await workspace.follow(first.path, pinned: nil)
    #expect(workspace.snapshot.branch == "review")
    #expect(workspace.branchCommits.count == 1)
}

@Test func gitFileWatcherDeliversChangesOutsideTheWorktree() async throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let worktree = temporary.appendingPathComponent("worktree")
    let metadata = temporary.appendingPathComponent("metadata")
    defer { try? FileManager.default.removeItem(at: temporary) }
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
    let watcher = try #require(TerminalGitFileWatcher(paths: [worktree.path, metadata.path]))
    let changes = watcher.changes
    try Data("new ref".utf8).write(to: metadata.appendingPathComponent("ref"), options: .atomic)
    let received = await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            for await _ in changes { return true }
            return false
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(4))
            return false
        }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
    #expect(received)
    withExtendedLifetime(watcher) {}
}

@Test func gitCommitDetailsAndReview() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ args: String...) throws {
        _ = try TerminalGit.git(args, in: root.path, readOnly: false)
    }

    try git("init", "-b", "main")
    try git("config", "user.name", "Jat Test")
    try git("config", "user.email", "jat@example.invalid")
    try git("config", "commit.gpgsign", "false")
    try git("remote", "add", "origin", "git@github.com:example/jat.git")
    let old = root.appendingPathComponent("old name.txt")
    try "first\n".write(to: old, atomically: true, encoding: .utf8)
    try Data([0, 1, 2]).write(to: root.appendingPathComponent("binary file"))
    try git("add", ".")
    try git("commit", "-m", "Subject", "-m", "Longer message.")
    try git("mv", "old name.txt", "new name.txt")
    try git("commit", "-m", "Rename")
    let head = try TerminalGit.snapshot(root.path).head
    let refs = try TerminalGit.refs(root.path, head: head)
    let commits = try TerminalGit.history(root.path, refs: refs, offset: 0)
    let rename = try #require(commits.first)
    let first = try #require(commits.last)
    let renameDetails = try TerminalGit.details(rename, in: root.path)
    #expect(renameDetails.files.first?.previousPath == "old name.txt")
    #expect(renameDetails.files.first?.path == "new name.txt")
    #expect(renameDetails.remoteURL?.absoluteString == "https://github.com/example/jat/commit/\(rename.id)")
    let details = try TerminalGit.details(first, in: root.path)
    #expect(details.email == "jat@example.invalid")
    #expect(details.message == "Subject\n\nLonger message.")
    #expect(details.files.first { $0.path == "binary file" }?.isBinary == true)
    let raw = try TerminalGit.commitDiff(first, in: root.path, path: nil)
    let patch = TerminalGitPatch(raw)
    #expect(patch.files.first { $0.path == "binary file" }?.hunks.isEmpty == true)
    #expect(patch.files.first { $0.path == "old name.txt" }?.additions == 1)
}
