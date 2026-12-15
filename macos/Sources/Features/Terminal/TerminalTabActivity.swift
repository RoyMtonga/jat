import Darwin
import Foundation

actor TerminalTabActivity {
    static let shared = TerminalTabActivity()

    enum Tool: String, Equatable, Sendable {
        case shell, bun, pnpm, npm, node, dotnet, next, vite, claude, codex

        var displayName: String? {
            switch self {
            case .shell: nil
            case .bun: "Bun"
            case .pnpm: "pnpm"
            case .npm: "npm"
            case .node: "Node.js"
            case .dotnet: ".NET"
            case .next: "Next.js"
            case .vite: "Vite"
            case .claude: "Claude Code"
            case .codex: "Codex"
            }
        }

        var assetName: String? {
            switch self {
            case .bun: "TerminalToolBun"
            case .pnpm: "TerminalToolPnpm"
            case .node: "TerminalToolNode"
            case .dotnet: "TerminalToolDotnet"
            case .next: "TerminalToolNext"
            case .vite: "TerminalToolVite"
            case .codex: "TerminalToolCodex"
            default: nil
            }
        }

        fileprivate static func executable(_ name: String) -> Self? {
            switch name {
            case "zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "csh", "nu": .shell
            case "bun", "bunx": .bun
            case "pnpm": .pnpm
            case "npm", "npx": .npm
            case "node", "nodejs": .node
            case "dotnet": .dotnet
            case "next", "next-server": .next
            case "vite": .vite
            case "claude", "claude-code": .claude
            case "codex": .codex
            default: nil
            }
        }
    }

    struct ForegroundTool: Equatable, Sendable {
        let tool: Tool
        var runtime: Tool?

        var displayName: String? {
            guard let name = tool.displayName else { return nil }
            guard let runtime = runtime?.displayName else { return name }
            return "\(name) · \(runtime)"
        }
    }

    struct Snapshot: Equatable, Sendable {
        var addresses: [String: [String]] = [:]
        var foregroundTools: [String: ForegroundTool] = [:]
    }

    struct ProcessEntry: Sendable {
        let pid: Int
        let parent: Int
        let group: Int
        let foregroundGroup: Int
        let tty: String?
        let executable: String
    }

    private var cached = Snapshot()
    private var lastProcessScan: ContinuousClock.Instant?
    private var listeningPIDs: Set<Int> = []
    private var lastListenerScan: ContinuousClock.Instant?
    private var monitoredTerminals: Set<String> = []

    func snapshot(terminals: Set<String>, urgent: Bool = false) -> Snapshot {
        guard !terminals.isEmpty else { return .init() }
        let now = ContinuousClock.now
        let processInterval: Duration = urgent ? .milliseconds(350) : .seconds(3)
        if terminals == monitoredTerminals, let lastProcessScan, now - lastProcessScan < processInterval {
            return cached
        }
        if terminals != monitoredTerminals {
            monitoredTerminals = terminals
            lastListenerScan = nil
        }
        lastProcessScan = now
        JatPerformance.event("Scan terminal processes")
        guard let listing = output("/bin/ps", ["-axww", "-o", "pid=,ppid=,pgid=,tpgid=,tty=,comm="]) else {
            cached.foregroundTools = [:]
            return cached
        }
        let processes = Self.parseProcesses(listing)
        let listenerInterval: Duration = urgent ? .seconds(1) : .seconds(6)
        if lastListenerScan.map({ now - $0 >= listenerInterval }) ?? true {
            JatPerformance.event("Scan terminal listeners")
            (cached.addresses, listeningPIDs) = listeners(in: processes, terminals: terminals)
            lastListenerScan = now
        }
        cached.foregroundTools = Self.foregroundTools(
            in: processes.filter { $0.tty.map(terminals.contains) == true },
            listeningPIDs: listeningPIDs, executablePath: executablePath, arguments: arguments
        )
        return cached
    }

    static func parseProcesses(_ listing: String) -> [ProcessEntry] {
        listing.split(separator: "\n").compactMap { line in
            let fields = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard fields.count == 6, let pid = Int(fields[0]), let parent = Int(fields[1]),
                  let group = Int(fields[2]), let foregroundGroup = Int(fields[3]) else { return nil }
            return ProcessEntry(
                pid: pid, parent: parent, group: group, foregroundGroup: foregroundGroup,
                tty: fields[4] == "??" || fields[4] == "?" ? nil : String(fields[4]),
                executable: fields[5].trimmingCharacters(in: .whitespaces)
            )
        }
    }

    static func foregroundTools(
        in processes: [ProcessEntry], listeningPIDs: Set<Int> = [],
        executablePath: (Int) -> String? = { _ in nil }, arguments: (Int) -> [String]
    ) -> [String: ForegroundTool] {
        var jobs: [String: [ProcessEntry]] = [:]
        for process in processes where process.group > 0 && process.group == process.foregroundGroup {
            guard let tty = process.tty else { continue }
            jobs[tty, default: []].append(process)
        }
        return jobs.compactMapValues { job in
            guard let leader = job.first(where: { $0.pid == $0.group }) else { return nil }
            let leaderTool = tool(for: leader, arguments: arguments)
            if leaderTool == .shell || leaderTool == .codex || leaderTool == .claude {
                return leaderTool.map { ForegroundTool(tool: $0) }
            }

            let candidates = job.compactMap { process -> (ProcessEntry, Tool)? in
                let identity = process.pid == leader.pid ? leaderTool : tool(for: process, arguments: arguments)
                return identity.map { (process, $0) }
            }
            if let agent = candidates.first(where: { $0.1 == .codex || $0.1 == .claude }) {
                return ForegroundTool(tool: agent.1)
            }

            let frameworks = candidates.filter { $0.1 == .next || $0.1 == .vite }
            if let (process, framework) = frameworks.first(where: { listeningPIDs.contains($0.0.pid) })
                ?? frameworks.first(where: { $0.0.executable.hasPrefix("next-server") })
                ?? frameworks.first {
                let executable = executablePath(process.pid).map(basename)
                let runtime = executable.flatMap(Tool.executable)
                return ForegroundTool(tool: framework, runtime: runtime == .node || runtime == .bun ? runtime : nil)
            }

            guard leaderTool == .npm || leaderTool == .pnpm else {
                return leaderTool.map { ForegroundTool(tool: $0) }
            }
            if candidates.contains(where: { $0.1 == .dotnet }) {
                return ForegroundTool(tool: .dotnet)
            }
            if candidates.contains(where: { $0.1 == .node && listeningPIDs.contains($0.0.pid) }) {
                return ForegroundTool(tool: .node)
            }
            if candidates.contains(where: { $0.1 == .bun && listeningPIDs.contains($0.0.pid) }) {
                return ForegroundTool(tool: .bun)
            }
            return leaderTool.map { ForegroundTool(tool: $0) }
        }
    }

    private static func tool(for process: ProcessEntry, arguments: (Int) -> [String]) -> Tool? {
        if process.executable.hasPrefix("next-server (") { return .next }
        let direct = packageManagerTitle(process.executable) ?? Tool.executable(basename(process.executable))
        guard direct == .node || direct == .bun || direct == .npm || direct == .pnpm else { return direct }

        let argv = arguments(process.pid)
        let launchedAs = argv.first.map(basename)
        if let titleTool = argv.first.flatMap(packageManagerTitle) { return titleTool }

        if let runtimeArgument = argv.dropFirst().first {
            let script = runtimeArgument == "run" && direct == .bun ? argv.dropFirst(2).first : runtimeArgument
            switch script.map(basename) {
            case "next" where script?.contains("/next/dist/bin/") == true || script?.contains("/.bin/") == true:
                return .next
            case "start-server.js" where script?.contains("/next/dist/server/lib/") == true:
                return .next
            case "vite.js" where script?.contains("/vite/bin/") == true:
                return .vite
            case "vite" where script?.contains("/.bin/") == true:
                return .vite
            case "codex.js" where script?.contains("/@openai/codex/") == true: return .codex
            case "cli.js" where script?.contains("/@anthropic-ai/claude-code/") == true: return .claude
            case "pnpm", "pnpm.cjs", "pnpm.js": return .pnpm
            case "npm-cli.js", "npx-cli.js": return .npm
            default: break
            }
        }
        return launchedAs.flatMap(Tool.executable) ?? direct
    }

    // Package managers can expose their command as the process title, including in ps comm.
    private static func packageManagerTitle(_ title: String) -> Tool? {
        if title.hasPrefix("npm ") { return .npm }
        if title.hasPrefix("pnpm ") { return .pnpm }
        return nil
    }

    private static func basename(_ path: String) -> String {
        let component = path.split(separator: "/").last ?? ""
        return String(component.drop(while: { $0 == "-" }))
    }

    private func executablePath(_ pid: Int) -> String? {
        guard let processID = Int32(exactly: pid) else { return nil }
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let count = proc_pidpath(processID, &path, UInt32(path.count))
        guard count > 0 else { return nil }
        return String(decoding: path.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    private func arguments(_ pid: Int) -> [String] {
        guard let processID = Int32(exactly: pid) else { return [] }
        var mib = [CTL_KERN, KERN_PROCARGS2, processID]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else { return [] }
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard count > 0 else { return [] }

        // The executable path and NUL padding precede argv. Stop before environment variables.
        let payload = buffer[MemoryLayout<Int32>.size..<size]
        guard let executableEnd = payload.firstIndex(of: 0) else { return [] }
        let argv = payload[executableEnd...].drop(while: { $0 == 0 })
        return argv.split(separator: 0, maxSplits: min(count, 3), omittingEmptySubsequences: false)
            .prefix(min(count, 3)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func listeners(
        in processes: [ProcessEntry], terminals: Set<String>
    ) -> ([String: [String]], Set<Int>) {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })

        func terminal(for pid: Int) -> String? {
            var pid = pid
            var visited = Set<Int>()
            while visited.insert(pid).inserted, let process = byPID[pid] {
                if let tty = process.tty { return terminals.contains(tty) ? tty : nil }
                pid = process.parent
            }
            return nil
        }

        let owners = Dictionary(uniqueKeysWithValues: byPID.keys.compactMap { pid in
            terminal(for: pid).map { (pid, $0) }
        })
        guard !owners.isEmpty else { return ([:], []) }
        let pids = owners.keys.map(String.init).joined(separator: ",")
        let sockets = output("/usr/sbin/lsof", [
            "-nP", "-a", "-p", pids, "-iTCP", "-sTCP:LISTEN", "-Fpn"
        ], allowedExitCodes: [0, 1]) ?? ""

        var addresses: [String: Set<String>] = [:]
        var listeningPIDs: Set<Int> = []
        var tty: String?
        var pid: Int?
        for field in sockets.split(separator: "\n") {
            if field.first == "p" {
                pid = Int(field.dropFirst())
                tty = pid.flatMap { owners[$0] }
            } else if field.first == "n", let tty {
                if let pid { listeningPIDs.insert(pid) }
                let endpoint = String(field.dropFirst())
                let address = endpoint.hasPrefix("*:") ? "localhost" + endpoint.dropFirst() : endpoint
                addresses[tty, default: []].insert(address)
            }
        }
        return (addresses.mapValues { $0.sorted() }, listeningPIDs)
    }

    private func output(_ executable: String, _ arguments: [String], allowedExitCodes: Set<Int32> = [0]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let stdout = Pipe()
        process.standardOutput = stdout
        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // lsof can return status 1 with valid records when only some requested PIDs match.
            return allowedExitCodes.contains(process.terminationStatus) ? String(decoding: data, as: UTF8.self) : nil
        } catch {
            return nil
        }
    }
}
