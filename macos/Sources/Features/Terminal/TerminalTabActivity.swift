import Darwin
import Foundation

actor TerminalTabActivity {
    static let shared = TerminalTabActivity()

    enum Tool: String, Equatable, Sendable {
        case shell, bun, pnpm, npm, node, claude, codex

        var displayName: String? {
            switch self {
            case .shell: nil
            case .bun: "Bun"
            case .pnpm: "pnpm"
            case .npm: "npm"
            case .node: "Node.js"
            case .claude: "Claude Code"
            case .codex: "Codex"
            }
        }

        var assetName: String? {
            switch self {
            case .bun: "TerminalToolBun"
            case .pnpm: "TerminalToolPnpm"
            case .node: "TerminalToolNode"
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
            case "claude", "claude-code": .claude
            case "codex": .codex
            default: nil
            }
        }
    }

    struct Snapshot: Equatable, Sendable {
        var addresses: [String: [String]] = [:]
        var foregroundTools: [String: Tool] = [:]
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
    private var lastListenerScan: ContinuousClock.Instant?

    func snapshot() -> Snapshot {
        let now = ContinuousClock.now
        if let lastProcessScan, now - lastProcessScan < .milliseconds(800) {
            return cached
        }
        lastProcessScan = now
        guard let listing = output("/bin/ps", ["-axww", "-o", "pid=,ppid=,pgid=,tpgid=,tty=,comm="]) else {
            cached.foregroundTools = [:]
            return cached
        }
        let processes = Self.parseProcesses(listing)
        cached.foregroundTools = Self.foregroundTools(in: processes, arguments: arguments)
        if lastListenerScan.map({ now - $0 >= .seconds(3) }) ?? true {
            cached.addresses = listenerAddresses(in: processes)
            lastListenerScan = now
        }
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
        in processes: [ProcessEntry], arguments: (Int) -> [String]
    ) -> [String: Tool] {
        var jobs: [String: [ProcessEntry]] = [:]
        for process in processes where process.group > 0 && process.group == process.foregroundGroup {
            guard let tty = process.tty else { continue }
            jobs[tty, default: []].append(process)
        }
        return jobs.compactMapValues { job in
            guard let leader = job.first(where: { $0.pid == $0.group }) else { return nil }
            let leaderTool = tool(for: leader, arguments: arguments)
            if leaderTool == .shell || leaderTool == .codex || leaderTool == .claude { return leaderTool }

            // Package managers and other wrappers can leave the actual agent in the same foreground job.
            for member in job where member.pid != leader.pid {
                let memberTool = tool(for: member, arguments: arguments)
                if memberTool == .codex || memberTool == .claude { return memberTool }
            }
            return leaderTool
        }
    }

    private static func tool(for process: ProcessEntry, arguments: (Int) -> [String]) -> Tool? {
        let direct = Tool.executable(basename(process.executable))
        guard direct == .node || direct == .bun || direct == .npm || direct == .pnpm else { return direct }

        let argv = arguments(process.pid)
        let launchedAs = argv.first.map(basename)
        // npm can rewrite argv[0] to its process title.
        if argv.first?.hasPrefix("npm ") == true { return .npm }
        if argv.first?.hasPrefix("pnpm ") == true { return .pnpm }

        let script = argv.dropFirst().first
        if let script {
            switch basename(script) {
            case "codex.js" where script.contains("/@openai/codex/"): return .codex
            case "cli.js" where script.contains("/@anthropic-ai/claude-code/"): return .claude
            case "pnpm", "pnpm.cjs", "pnpm.js": return .pnpm
            case "npm-cli.js", "npx-cli.js": return .npm
            default: break
            }
        }
        return launchedAs.flatMap(Tool.executable) ?? direct
    }

    private static func basename(_ path: String) -> String {
        let component = path.split(separator: "/").last ?? ""
        return String(component.drop(while: { $0 == "-" }))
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
        return argv.split(separator: 0, maxSplits: min(count, 2), omittingEmptySubsequences: false)
            .prefix(min(count, 2)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func listenerAddresses(in processes: [ProcessEntry]) -> [String: [String]] {
        let sockets = output("/usr/sbin/lsof", [
            "-nP", "-a", "-u", NSUserName(), "-iTCP", "-sTCP:LISTEN", "-Fpn"
        ]) ?? ""
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })

        func terminal(for pid: Int) -> String? {
            var pid = pid
            var visited = Set<Int>()
            while visited.insert(pid).inserted, let process = byPID[pid] {
                if let tty = process.tty { return tty }
                pid = process.parent
            }
            return nil
        }

        var addresses: [String: Set<String>] = [:]
        var tty: String?
        for field in sockets.split(separator: "\n") {
            if field.first == "p" {
                tty = Int(field.dropFirst()).flatMap(terminal(for:))
            } else if field.first == "n", let tty {
                let endpoint = String(field.dropFirst())
                let address = endpoint.hasPrefix("*:") ? "localhost" + endpoint.dropFirst() : endpoint
                addresses[tty, default: []].insert(address)
            }
        }
        return addresses.mapValues { $0.sorted() }
    }

    private func output(_ executable: String, _ arguments: [String]) -> String? {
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
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        } catch {
            return nil
        }
    }
}
