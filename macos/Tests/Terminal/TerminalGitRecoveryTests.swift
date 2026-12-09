import Foundation
import Testing
@testable import Ghostty

@Test func gitFeedbackPreservesFetchOutputAndDetectsConflicts() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: base) }
    let remote = base.appendingPathComponent("remote")
    let local = base.appendingPathComponent("local")
    let other = base.appendingPathComponent("other")

    func git(_ directory: URL, _ args: String...) throws {
        _ = try TerminalGit.git(args, in: directory.path, readOnly: false)
    }
    func identity(_ directory: URL) throws {
        try git(directory, "config", "user.name", "Jat Test")
        try git(directory, "config", "user.email", "jat@example.invalid")
        try git(directory, "config", "commit.gpgSign", "false")
        try git(directory, "config", "core.hooksPath", "/dev/null")
    }
    func write(_ content: String, in directory: URL) throws {
        try content.write(to: directory.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        try git(directory, "add", "shared.txt")
        try git(directory, "commit", "-m", content)
    }

    try git(base, "init", "--bare", "-b", "main", remote.path)
    try git(base, "clone", remote.path, local.path)
    try git(local, "switch", "-C", "main")
    try identity(local)
    try write("base\n", in: local)
    try git(local, "push", "--porcelain", "--set-upstream", "--", "origin", "refs/heads/main:refs/heads/main")
    try git(base, "clone", remote.path, other.path)
    try identity(other)
    let initialTarget = try TerminalGit.forcePushTarget(in: local.path)
    let originalLease = try #require(initialTarget)
    #expect(originalLease.remote == "origin")
    #expect(originalLease.branch == "main")

    try write("local\n", in: local)
    try write("remote\n", in: other)
    try git(other, "push")
    let pull = try TerminalGit.command(["pull", "--ff-only"], in: local.path, readOnly: false, timeout: 10)
    #expect(!pull.succeeded)
    #expect(!pull.timedOut)
    let diverged = try TerminalGit.snapshot(local.path)
    #expect(diverged.upstream == "origin/main")
    #expect(diverged.ahead == 1)
    #expect(diverged.behind == 1)
    #expect(diverged.operation == nil)
    #expect(TerminalGitNotice.failure(action: "Pull", result: pull, snapshot: diverged).recovery == .rebase)
    #expect(try TerminalGit.forcePushTarget(in: local.path)?.expectedRemoteHead != originalLease.expectedRemoteHead)

    let rebase = try TerminalGit.command(["pull", "--rebase"], in: local.path, readOnly: false, timeout: 10)
    #expect(!rebase.succeeded)
    let paused = try TerminalGit.snapshot(local.path)
    #expect(paused.operation?.kind == .rebase)
    #expect(paused.conflicts == ["shared.txt"])
    #expect(TerminalGitNotice.failure(action: "Pull (Rebase)", result: rebase, snapshot: paused).recovery == .changes)
    try git(local, "rebase", "--abort")
    let restored = try TerminalGit.snapshot(local.path)
    #expect(restored.operation == nil)
    #expect(restored.head == diverged.head)
    #expect(restored.conflicts.isEmpty)

    let again = try TerminalGit.command(["pull", "--rebase"], in: local.path, readOnly: false, timeout: 10)
    #expect(!again.succeeded)
    try "resolved\n".write(to: local.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
    try git(local, "add", "shared.txt")
    try git(local, "-c", "core.editor=/usr/bin/true", "rebase", "--continue")
    let continued = try TerminalGit.snapshot(local.path)
    #expect(continued.operation == nil)
    #expect(continued.conflicts.isEmpty)
    #expect(continued.ahead == 1)
    #expect(continued.behind == 0)
}

@Test func gitOutputRedactsCredentialsAndRecognizesRemotes() {
    let sanitized = TerminalGit.CommandResult.redact("""
        https://user:placeholder-secret@example.invalid/repo?token=placeholder-token
        Authorization: Bearer placeholder-bearer
        Cookie: id=placeholder-cookie
        """)
    #expect(!sanitized.contains("placeholder"))
    #expect(sanitized.contains("example.invalid/repo"))

    func failure(_ message: String, status: Int32 = 1, timedOut: Bool = false) -> TerminalGit.CommandResult {
        .init(started: Date(), duration: 1, status: status, timedOut: timedOut, stdout: Data(),
              stderr: Data(message.utf8), stdoutTruncated: false, stderrTruncated: false)
    }
    #expect(TerminalGitNotice.failure(action: "Push", result: failure("fatal: has no upstream branch"), snapshot: nil).recovery == .publish)
    #expect(TerminalGitNotice.failure(action: "Fetch", result: failure("Could not resolve host"), snapshot: nil).recovery == .retryFetch)
    let rejectedPush = TerminalGitNotice.failure(action: "Push", result: failure("non-fast-forward"), snapshot: nil)
    #expect(rejectedPush.recovery == .fetch)
    #expect(rejectedPush.message == "Push rejected. Fetch remote changes before retrying.")
    #expect(TerminalGitNotice.failure(action: "Fetch", result: failure("Permission denied (publickey)."), snapshot: nil).recovery == .terminal)
    #expect(TerminalGitNotice.failure(action: "Push", result: failure("", timedOut: true), snapshot: nil).message.contains("timed out"))
}

@Test func gitCommandCapturesHookFailureAndTimeout() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ args: String...) throws {
        _ = try TerminalGit.git(args, in: root.path, readOnly: false)
    }

    try git("init", "-b", "main")
    try git("config", "user.name", "Jat Test")
    try git("config", "user.email", "jat@example.invalid")
    try git("config", "commit.gpgSign", "false")
    let hooks = root.appendingPathComponent("test-hooks", isDirectory: true)
    try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: false)
    let hook = hooks.appendingPathComponent("pre-commit")
    try "#!/bin/sh\nprintf 'pre-commit rejected this change\\n' >&2\nexit 1\n"
        .write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try git("config", "core.hooksPath", hooks.path)
    try "draft\n".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    try git("add", "notes.txt")
    let rejected = try TerminalGit.command(["commit", "-m", "Draft"], in: root.path, readOnly: false, timeout: 10)
    #expect(!rejected.succeeded)
    #expect(String(decoding: rejected.stderr, as: UTF8.self).contains("pre-commit rejected"))
    #expect(TerminalGitNotice.failure(action: "Commit", result: rejected, snapshot: nil).message.contains("Git hook"))
    #expect(try TerminalGit.snapshot(root.path).changes.contains(where: \.staged))

    let timedOut = try TerminalGit.command(["-c", "alias.jat-test-wait=!sleep 3", "jat-test-wait"],
                                           in: root.path, readOnly: false, timeout: 0.2)
    #expect(timedOut.timedOut)
    #expect(!timedOut.succeeded)
    #expect(timedOut.duration < 2)
}

@Test func gitCommandDrainsBothStreamsAndKeepsOutputLimits() throws {
    let result = try TerminalGit.command(
        ["-c", "alias.jat-test-output=!head -c 90000 /dev/zero; head -c 90000 /dev/zero >&2; printf tail >&2",
         "jat-test-output"], in: FileManager.default.temporaryDirectory.path, readOnly: true, outputLimit: 1024
    )
    #expect(result.succeeded)
    #expect(result.stdout.count == 1024)
    #expect(result.stderr.count == 64 * 1024)
    #expect(result.stderr.suffix(4) == Data("tail".utf8))
    #expect(result.stdoutTruncated)
    #expect(result.stderrTruncated)
}

@Test func cancellingGitReadWakesRunnerAfterOutputCloses() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let task = Task {
        try await TerminalGit.run {
            try TerminalGit.command(["-c", "alias.jat-test-wait=!exec 1>&- 2>&-; touch started; sleep 6; touch survived",
                                     "jat-test-wait"], in: directory.path, readOnly: true)
        }
    }
    defer { task.cancel() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    let started = directory.appendingPathComponent("started").path
    while !FileManager.default.fileExists(atPath: started), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(FileManager.default.fileExists(atPath: started))
    let cancelled = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(cancelled.duration(to: .now) < .seconds(2))
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("survived").path))
}
