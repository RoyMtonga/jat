import AppKit
import CryptoKit

/// A one-time checkpoint for explicit app restarts, independent of normal window restoration.
struct RestartWorkspace: Codable {
    struct Group: Codable {
        let frame: CGRect
        let tabs: [Data]
        let selectedTab: Int
    }

    let schemaVersion: Int
    let savedAt: Date
    let groups: [Group]
    let focusedGroup: Int?

    private static var checkpoint: URL {
        let bundle = Bundle.main
        let digest = SHA256.hash(data: Data(bundle.bundleURL.resolvingSymlinksInPath().path.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(bundle.bundleIdentifier ?? "dev.royy.vertical-terminal", isDirectory: true)
            .appendingPathComponent("Restart", isDirectory: true)
            .appendingPathComponent(digest + ".json")
    }

    @MainActor
    static func save() throws {
        var groups: [Group] = []
        var seen: Set<ObjectIdentifier> = []
        var focusedGroup: Int?
        let encoder = JSONEncoder()
        let keyWindow = NSApp.keyWindow ?? TerminalController.lastMain?.window
        for controller in TerminalController.all {
            guard let window = controller.window, !controller.surfaceTree.isEmpty else { continue }
            let windows = window.tabGroup?.windows ?? [window]
            guard seen.insert(ObjectIdentifier(windows.first ?? window)).inserted else { continue }
            let tabs = windows.filter {
                ($0.windowController as? TerminalController)?.surfaceTree.isEmpty == false
            }
            let selected = window.tabGroup?.selectedWindow ?? window
            let encoded = try tabs.compactMap { tab in
                try (tab.windowController as? TerminalController).map { try encoder.encode(TerminalRestorableState(from: $0)) }
            }
            if tabs.contains(where: { $0 === keyWindow }) { focusedGroup = groups.count }
            groups.append(.init(frame: selected.frame, tabs: encoded,
                                selectedTab: tabs.firstIndex(where: { $0 === selected }) ?? 0))
        }
        let state = Self(schemaVersion: 1, savedAt: .now, groups: groups, focusedGroup: focusedGroup)
        let url = checkpoint
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try encoder.encode(state).write(to: url, options: .atomic)
    }

    static func pending() -> Self? {
        guard let data = try? Data(contentsOf: checkpoint),
              let state = try? JSONDecoder().decode(Self.self, from: data),
              state.schemaVersion == 1, abs(state.savedAt.timeIntervalSinceNow) < 30 * 60,
              state.groups.allSatisfy({ $0.tabs.indices.contains($0.selectedTab) }) else { return nil }
        return state
    }

    static func discard() {
        try? FileManager.default.removeItem(at: checkpoint)
    }

    @MainActor
    func restore(using ghostty: Ghostty.App) {
        let decoder = JSONDecoder()
        var restoredGroups: [Int: TerminalController] = [:]
        for (groupIndex, group) in groups.enumerated() {
            var prior: NSWindow?
            var selected: TerminalController?
            for (index, encoded) in group.tabs.enumerated() {
                guard let state = try? decoder.decode(TerminalRestorableState.self, from: encoded),
                      !state.surfaceTree.isEmpty else { continue }
                let controller = state.makeController(ghostty)
                guard let window = controller.window else { continue }
                window.setFrame(group.frame, display: false)
                let tabbed = prior?.addTabbedWindowSafely(window, ordered: .above) ?? false
                if !tabbed { controller.showWindow(nil) }
                prior = window
                if selected == nil || index == group.selectedTab { selected = controller }
            }
            if let selected, let window = selected.window {
                window.tabGroup?.selectedWindow = window
                window.orderFront(nil)
                restoredGroups[groupIndex] = selected
            }
        }
        let focused = focusedGroup.flatMap { restoredGroups[$0] } ?? restoredGroups[groups.indices.last ?? 0]
        focused?.window?.makeKeyAndOrderFront(nil)
        if let focused, let surface = focused.focusedSurface ?? focused.surfaceTree.first {
            Ghostty.moveFocus(to: surface)
        }
        Self.discard()
    }
}
