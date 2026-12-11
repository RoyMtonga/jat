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
        let selectedGroup = focusedGroup ?? groups.indices.last
        let restoreOrder = groups.indices.sorted {
            if $0 == selectedGroup { return $1 != selectedGroup }
            if $1 == selectedGroup { return false }
            return $0 < $1
        }

        func restoreTab(_ group: Group, at index: Int) -> (TerminalController, NSWindow)? {
            guard let state = try? decoder.decode(TerminalRestorableState.self, from: group.tabs[index]),
                  !state.surfaceTree.isEmpty else { return nil }
            let controller = state.makeController(ghostty)
            guard let window = controller.window else { return nil }
            window.setFrame(group.frame, display: false)
            return (controller, window)
        }

        func restoreSelectedTab(_ group: Group) -> (Int, TerminalController, NSWindow)? {
            for index in [group.selectedTab] + group.tabs.indices.filter({ $0 != group.selectedTab }) {
                if let (controller, window) = restoreTab(group, at: index) {
                    return (index, controller, window)
                }
            }
            return nil
        }

        var initial: (group: Int, tab: Int, controller: TerminalController, window: NSWindow)?
        for index in restoreOrder {
            if let (tab, controller, window) = restoreSelectedTab(groups[index]) {
                initial = (index, tab, controller, window)
                break
            }
        }
        guard let initial else {
            Self.discard()
            return
        }
        initial.controller.showWindow(nil)
        initial.window.makeKeyAndOrderFront(nil)
        JatPerformance.event("Selected restart tab restored")
        if let surface = initial.controller.focusedSurface ?? initial.controller.surfaceTree.first {
            Ghostty.moveFocus(to: surface)
        }

        Task { @MainActor in
            for index in restoreOrder {
                try? await Task.sleep(for: .milliseconds(16))
                let group = groups[index]
                let selected: Int
                let anchor: NSWindow
                if index == initial.group {
                    selected = initial.tab
                    anchor = initial.window
                } else {
                    guard let (tab, _, window) = restoreSelectedTab(group) else { continue }
                    selected = tab
                    anchor = window
                    anchor.orderBack(nil)
                }

                var last = anchor
                for offset in group.tabs.indices where offset != selected {
                    guard anchor.isVisible || anchor.tabGroup?.windows.contains(where: { $0.isVisible }) == true
                    else { break }
                    guard let (_, window) = restoreTab(group, at: offset) else { continue }
                    let current = anchor.tabGroup?.selectedWindow ?? anchor
                    let beforeAnchor = offset < selected
                    let neighbor = beforeAnchor ? anchor : last
                    if neighbor.addTabbedWindowSafely(window, ordered: beforeAnchor ? .below : .above) {
                        anchor.tabGroup?.selectedWindow = current
                        if !beforeAnchor { last = window }
                    } else {
                        window.orderBack(nil)
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            JatPerformance.event("Restart workspace restored")
            if Self.pending()?.savedAt == savedAt { Self.discard() }
        }
    }
}
