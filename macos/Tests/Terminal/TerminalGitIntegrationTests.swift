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
