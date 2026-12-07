import Testing
@testable import Ghostty

struct TerminalTabActivityTests {
    @Test func identifiesForegroundToolsAndIdleShells() {
        let processes = TerminalTabActivity.parseProcesses("""
            10 1 10 10 ttys001  -zsh
            11 10 11 10 ttys001 /opt/bin/codex
            20 1 20 20 ttys002 /opt/bin/bun
            30 1 30 30 ttys003 /opt/bin/pnpm
            31 30 30 30 ttys003 /opt/bin/node
            40 1 40 40 ttys004 /opt/bin/npm
            50 1 50 50 ttys005 /Applications/Local Tools/node
            60 1 60 60 ttys006 /opt/bin/claude-code
            70 1 70 70 ttys007 /opt/bin/codex
            80 1 80 80 ttys008 /usr/bin/grep
            90 1 90 90 ?? /opt/bin/claude
            """)
        #expect(TerminalTabActivity.foregroundTools(in: processes) { _ in [] } == [
            "ttys001": .shell, "ttys002": .bun, "ttys003": .pnpm, "ttys004": .npm,
            "ttys005": .node, "ttys006": .claude, "ttys007": .codex
        ])
    }

    @Test func resolvesAgentLaunchedThroughNpm() {
        let processes = TerminalTabActivity.parseProcesses("""
            10 1 10 10 ttys001 /opt/bin/node
            11 10 10 10 ttys001 /opt/bin/node
            """)
        let commands = [
            10: ["npm exec @openai/codex"],
            11: ["node", "/cache/node_modules/@openai/codex/bin/codex.js"]
        ]
        #expect(TerminalTabActivity.foregroundTools(in: processes) { commands[$0] ?? [] } == ["ttys001": .codex])
    }

    @Test func doesNotMatchArbitraryArgumentsOrPreferNodeOverPackageManager() {
        let processes = TerminalTabActivity.parseProcesses("""
            10 1 10 10 ttys001 /opt/bin/node
            11 10 10 10 ttys001 /opt/bin/node
            20 1 20 20 ttys002 /opt/bin/node
            """)
        let commands = [
            10: ["node", "/opt/lib/pnpm.cjs", "run", "dev"],
            11: ["node", "/project/server.js"],
            20: ["node", "/project/codex.js", "claude"]
        ]
        #expect(TerminalTabActivity.foregroundTools(in: processes) { commands[$0] ?? [] } == [
            "ttys001": .pnpm, "ttys002": .node
        ])
    }
}
