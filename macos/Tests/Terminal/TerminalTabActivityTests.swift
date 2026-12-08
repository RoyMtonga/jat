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
            40 1 40 40 ttys004  npm run dev:all
            50 1 50 50 ttys005 /Applications/Local Tools/node
            60 1 60 60 ttys006 /opt/bin/claude-code
            70 1 70 70 ttys007 /opt/bin/codex
            80 1 80 80 ttys008 /usr/bin/grep
            90 1 90 90 ?? /opt/bin/claude
            """)
        #expect(TerminalTabActivity.foregroundTools(in: processes) { _ in [] }.mapValues(\.tool) == [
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
        #expect(TerminalTabActivity.foregroundTools(in: processes) { commands[$0] ?? [] }.mapValues(\.tool) == ["ttys001": .codex])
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
        #expect(TerminalTabActivity.foregroundTools(in: processes) { commands[$0] ?? [] }.mapValues(\.tool) == [
            "ttys001": .pnpm, "ttys002": .node
        ])
    }

    @Test func showsNodeForListeningChildInTheForegroundJob() {
        let processes = TerminalTabActivity.parseProcesses("""
            10 1 10 10 ttys001 npm run dev:all
            11 10 10 10 ttys001 /opt/bin/node
            20 1 20 20 ttys002 -zsh
            21 20 21 20 ttys002 /opt/bin/node
            30 1 30 30 ttys003 npm install
            """)
        let tools = TerminalTabActivity.foregroundTools(
            in: processes, listeningPIDs: [11, 21, 29]
        ) { _ in [] }
        #expect(tools.mapValues(\.tool) == ["ttys001": .node, "ttys002": .shell, "ttys003": .npm])
    }

    @Test func identifiesDotnetThroughThePackageManager() {
        let processes = TerminalTabActivity.parseProcesses("""
            10 1 10 10 ttys001 node
            11 10 10 10 ttys001 /usr/local/share/dotnet/dotnet
            12 11 10 10 ttys001 /project/bin/Debug/net10.0/RaidBackendAspNet
            20 1 20 20 ttys002 pnpm
            21 20 21 20 ttys002 dotnet
            30 1 30 30 ttys003 dotnet
            """)
        let arguments = [10: ["node", "/opt/bin/pnpm", "dev:backend"]]
        #expect(TerminalTabActivity.foregroundTools(in: processes) { arguments[$0] ?? [] }.mapValues(\.tool) == [
            "ttys001": .dotnet, "ttys002": .pnpm, "ttys003": .dotnet
        ])
    }

    @Test func prefersTheFrameworkAndUsesTheServerExecutableForRuntime() {
        let processes = TerminalTabActivity.parseProcesses("""
            10 1 10 10 ttys001 bun
            11 10 10 10 ttys001 bun
            12 11 10 10 ttys001 next-server (v16.1.0)
            20 1 20 20 ttys002 pnpm
            21 20 20 20 ttys002 node
            30 1 30 30 ttys003 npm
            31 30 30 30 ttys003 next-server (v16.1.0)
            40 1 40 40 ttys004 bun
            """)
        let arguments = [
            11: ["bun", "run", "/project/node_modules/next/dist/bin/next"],
            21: ["node", "/project/node_modules/vite/bin/vite.js"],
            40: ["bun", "/project/node_modules/.bin/vite"],
        ]
        let paths = [11: "/opt/bin/bun", 12: "/opt/bin/node", 21: "/opt/bin/node", 40: "/opt/bin/bun"]
        let tools = TerminalTabActivity.foregroundTools(
            in: processes, listeningPIDs: [12, 21], executablePath: { paths[$0] }
        ) { arguments[$0] ?? [] }
        #expect(tools["ttys001"] == .init(tool: .next, runtime: .node))
        #expect(tools["ttys002"] == .init(tool: .vite, runtime: .node))
        #expect(tools["ttys003"] == .init(tool: .next))
        #expect(tools["ttys004"]?.displayName == "Vite · Bun")
    }
}
