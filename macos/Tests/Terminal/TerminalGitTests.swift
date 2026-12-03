import Foundation
import Testing
@testable import Ghostty

struct TerminalGitTests {
    @Test func parsesStagedAndUnstagedPaths() {
        let input = [
            "# branch.head main",
            "# branch.oid (initial)",
            "1 MM N... 100644 100644 100644 a b notes with spaces",
            "2 RM N... 100644 100644 100644 a b R100 new name",
            "old name",
            "u UU N... 100644 100644 100644 100644 a b c conflict",
            "? -new\tfile",
        ].joined(separator: "\0") + "\0"
        let snapshot = TerminalGit.parseStatus(Data(input.utf8))
        #expect(snapshot.branch == "main")
        #expect(snapshot.head == nil)
        #expect(snapshot.changes.count == 6)
        #expect(snapshot.changes.filter { $0.path == "notes with spaces" }.map(\.staged) == [true, false])
        #expect(snapshot.changes.first { $0.status == "R" }?.previousPath == "old name")
        #expect(snapshot.changes.first { $0.status == "U" }?.path == "conflict")
        #expect(snapshot.changes.last?.path == "-new\tfile")
    }

    @Test func connectsMergeLanesAcrossBatches() {
        func commit(_ id: String, _ parents: [String]) -> TerminalGit.Commit {
            .init(id: id, parents: parents, subject: id, author: "Jat", date: .distantPast)
        }
        var lanes = TerminalGit.GraphLanes()
        let firstPage = [commit("merge", ["left", "right"]), commit("left", ["root"])]
            .map { lanes.append($0) }
        let secondPage = [commit("right", ["root"]), commit("root", [])].map { lanes.append($0) }
        #expect(firstPage[0].outgoing.map(\.to) == [0, 1])
        #expect(secondPage[0].lane == 1)
        #expect(secondPage[0].outgoing.contains { $0.from == 1 && $0.to == 0 })
        #expect(secondPage[1].outgoing.isEmpty)
    }
}

@Test func gitPatchNumbersAndPairsReplacementRows() throws {
    let patch = TerminalGitPatch([
        "diff --git a/site.tsx b/site.tsx",
        "--- a/site.tsx",
        "+++ b/site.tsx",
        "@@ -10,3 +10,2 @@",
        " context",
        "-const title = \"old\"",
        "-const extra = 1",
        "+const title = \"new\"",
        "\\ No newline at end of file",
    ].joined(separator: "\n"))
    let file = try #require(patch.files.first)
    let rows = try #require(file.hunks.first).splitRows
    #expect(file.path == "site.tsx")
    #expect(file.additions == 1)
    #expect(file.deletions == 2)
    #expect(rows[0].left?.old == 10)
    #expect(rows[1].left?.old == 11)
    #expect(rows[1].right?.new == 11)
    #expect(rows[2].right == nil)
    #expect(TerminalGitPatch.changedSpan("🔍 old!", comparedTo: "🔍 new!") == 3..<6)
}

@Test func gitRemoteCommitLinksRemoveCredentials() {
    #expect(TerminalGit.commitURL(remote: "https://token@gitlab.com/group/project.git", id: "abcd")?.absoluteString
            == "https://gitlab.com/group/project/-/commit/abcd")
    #expect(TerminalGit.commitURL(remote: "git@ssh.dev.azure.com:v3/org/project/repo", id: "abcd")?.absoluteString
            == "https://dev.azure.com/org/project/_git/repo/commit/abcd")
    #expect(TerminalGit.commitURL(remote: "ssh://git@local.example/org/repo", id: "abcd") == nil)
}

@Test(arguments: [
    ("view.ts", "const value: string = 'hi'"),
    ("view.tsx", "const value = <div>Hello</div>"),
    ("script.js", "const value = 'hi'"),
    ("View.swift", "let value = \"hi\""),
    ("config.json", "{\"value\": 42}"),
    ("script.sh", "echo \"hello\""),
])
func gitDiffHighlightsSupportedSource(path: String, source: String) {
    #expect(TerminalGitSyntax.highlight(source, path: path)[1]?.isEmpty == false)
}
