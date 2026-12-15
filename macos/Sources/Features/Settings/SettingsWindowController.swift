import AppKit
import GhosttyKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    enum Pane: String, CaseIterable {
        case appearance, terminal, shortcuts

        var title: String { rawValue.capitalized }

        var symbol: String {
            switch self {
            case .appearance: "paintbrush"
            case .terminal: "terminal"
            case .shortcuts: "keyboard"
            }
        }

        var identifier: NSToolbarItem.Identifier { .init(rawValue) }
    }

    private static let panePreference = "SettingsSelectedPane"
    private let model: SettingsModel
    private var pane: Pane

    init(ghostty: Ghostty.App) {
        model = SettingsModel(ghostty: ghostty)
        pane = UserDefaults.ghostty.string(forKey: Self.panePreference).flatMap(Pane.init(rawValue:)) ?? .appearance
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 570, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.toolbarStyle = .preference
        window.center()
        window.setFrameAutosaveName("JatSettings")

        let toolbar = NSToolbar(identifier: "JatSettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        select(pane)
    }

    required init?(coder: NSCoder) { nil }

    func show() {
        model.refresh()
        window?.makeKeyAndOrderFront(nil)
    }

    @IBAction func close(_ sender: Any?) {
        window?.performClose(sender)
    }

    func configurationDidChange() {
        guard window?.isVisible == true else { return }
        model.refresh()
    }

    private func select(_ pane: Pane) {
        self.pane = pane
        window?.title = pane.title
        window?.toolbar?.selectedItemIdentifier = pane.identifier
        window?.contentViewController = NSHostingController(rootView: SettingsView(pane: pane, model: model))
        UserDefaults.ghostty.set(pane.rawValue, forKey: Self.panePreference)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Pane.allCases.map(\.identifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = Pane(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.paletteLabel = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(selectToolbarItem(_:))
        return item
    }

    @objc private func selectToolbarItem(_ item: NSToolbarItem) {
        guard let pane = Pane(rawValue: item.itemIdentifier.rawValue) else { return }
        select(pane)
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    struct Shortcut: Identifiable {
        let label: String
        let keys: String?
        var id: String { label }
    }

    @Published private(set) var configuration: SettingsConfiguration?
    @Published private(set) var shortcuts: [Shortcut] = []
    @Published private(set) var fontSize: Double = 13
    @Published private(set) var restoreWindows = "default"
    @Published private(set) var inheritDirectory = true
    @Published private(set) var errors: [SettingsConfiguration.Key: String] = [:]

    let themes: [String]
    private let ghostty: Ghostty.App

    init(ghostty: Ghostty.App) {
        self.ghostty = ghostty
        let resources = ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? Bundle.main.resourceURL?.appendingPathComponent("ghostty", isDirectory: true)
        let directories = [Self.xdgConfig.appendingPathComponent("ghostty/themes"),
                           resources?.appendingPathComponent("themes")].compactMap { $0 }
        let files = directories.flatMap {
            (try? FileManager.default.contentsOfDirectory(
                at: $0, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
            )) ?? []
        }
        themes = Set(files.filter { !$0.hasDirectoryPath }.map(\.lastPathComponent))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static var xdgConfig: URL {
        if let path = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
    }

    private func readConfiguration() -> SettingsConfiguration? {
        guard let file = ghostty.editableConfigURL else { return nil }
        let roots: [URL]
        if ghostty.hasExplicitConfigPath {
            roots = [file]
        } else {
            let xdg = Self.xdgConfig.appendingPathComponent("vertical-terminal", isDirectory: true)
            let support = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.royy.vertical-terminal")
            roots = [xdg.appendingPathComponent("config"), xdg.appendingPathComponent("config.ghostty"),
                     support.appendingPathComponent("config"), support.appendingPathComponent("config.ghostty")]
        }
        return SettingsConfiguration(file: file, roots: roots, arguments: Array(CommandLine.arguments.dropFirst()))
    }

    func refresh() {
        configuration = readConfiguration()
        fontSize = ghostty.config.settingsFontSize
        restoreWindows = ghostty.config.windowSaveState
        inheritDirectory = ghostty.config.inheritsWorkingDirectory
        shortcuts = Self.readShortcuts(ghostty.config)
    }

    func openConfiguration() { ghostty.openConfig() }

    func set(_ key: SettingsConfiguration.Key, to value: String, disableLocalColors: Bool = false) {
        do {
            guard let config = readConfiguration() else { throw SettingsConfiguration.Failure.noConfig }
            if key == .theme, !value.isEmpty, let source = config.themeOverrideSource(removingLocalColors: disableLocalColors) {
                throw SettingsConfiguration.Failure.overridden(source)
            }
            let edit = try config.edit(key, value: value, disableLocalColors: disableLocalColors)
            if edit.original != edit.updated {
                // Use a sibling so Ghostty resolves relative includes against the same directory.
                let candidate = edit.file.deletingLastPathComponent()
                    .appendingPathComponent(".jat-settings-\(UUID().uuidString).ghostty")
                defer { try? FileManager.default.removeItem(at: candidate) }
                try edit.updated.write(to: candidate, atomically: true, encoding: .utf8)
                let baseline = Ghostty.Config(at: edit.file.path)
                let proposed = Ghostty.Config(at: candidate.path)
                guard proposed.loaded else {
                    throw SettingsConfiguration.Failure.validation("Jat couldn’t validate the new setting.")
                }
                if let error = proposed.errors.first(where: { !baseline.errors.contains($0) }) {
                    throw SettingsConfiguration.Failure.validation(error)
                }
                try edit.commit()
                ghostty.reloadConfig()
            }
            errors[key] = nil
            refresh()
        } catch {
            errors[key] = error.localizedDescription
            refresh()
        }
    }

    func setFontSize(_ size: Double) {
        guard size.isFinite, size > 0 else {
            errors[.fontSize] = "Enter a font size greater than zero."
            return
        }
        set(.fontSize, to: String(size))
    }

    private static func readShortcuts(_ config: Ghostty.Config) -> [Shortcut] {
        let actions = [
            ("New Tab", "new_tab"), ("Close Tab", "close_tab"), ("Previous Tab", "previous_tab"),
            ("Next Tab", "next_tab"), ("Split Right", "new_split:right"), ("Split Down", "new_split:down"),
            ("Previous Split", "goto_split:previous"), ("Next Split", "goto_split:next"),
            ("Zoom Split", "toggle_split_zoom"), ("Find", "start_search"),
            ("Command Palette", "toggle_command_palette"),
        ]
        var rows = actions.map { label, action in
            if let shortcut = config.keyboardShortcut(for: action) {
                return Shortcut(label: label, keys: Self.keys(shortcut.key.character, modifiers: shortcut.modifiers))
            }
            if let trigger = config.keybindTrigger(for: action), trigger.tag == GHOSTTY_TRIGGER_PHYSICAL,
               let key = Ghostty.Input.Key(cKey: trigger.key.physical) {
                let modifiers = EventModifiers(nsFlags: Ghostty.eventModifierFlags(mods: trigger.mods))
                return Shortcut(label: label, keys: Self.modifierPrefix(modifiers) + key.rawValue.uppercased())
            }
            return Shortcut(label: label, keys: nil)
        }
        for (label, selector) in [
            ("Toggle Sidebar", "toggleVerticalTabs:"), ("Switch Sidebar View", "switchSidebarView:"),
        ] {
            let item = Self.menuItem(in: NSApp.mainMenu, action: NSSelectorFromString(selector))
            let key = item?.keyEquivalent.first
            var modifiers: EventModifiers = []
            if let flags = item?.keyEquivalentModifierMask {
                if flags.contains(.command) { modifiers.insert(.command) }
                if flags.contains(.option) { modifiers.insert(.option) }
                if flags.contains(.control) { modifiers.insert(.control) }
                if flags.contains(.shift) || key?.isUppercase == true { modifiers.insert(.shift) }
            }
            rows.append(Shortcut(label: label, keys: key.map { Self.keys($0, modifiers: modifiers) }))
        }
        return rows
    }

    private static func menuItem(in menu: NSMenu?, action: Selector) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if item.action == action { return item }
            if let child = menuItem(in: item.submenu, action: action) { return child }
        }
        return nil
    }

    private static func modifierPrefix(_ modifiers: EventModifiers) -> String {
        [(EventModifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { modifiers.contains($0.0) }.map(\.1).joined()
    }

    private static func keys(_ key: Character, modifiers: EventModifiers) -> String {
        let label = switch key {
        case KeyEquivalent.upArrow.character: "↑"
        case KeyEquivalent.downArrow.character: "↓"
        case KeyEquivalent.leftArrow.character: "←"
        case KeyEquivalent.rightArrow.character: "→"
        case KeyEquivalent.tab.character: "⇥"
        case KeyEquivalent.delete.character: "⌫"
        case KeyEquivalent.return.character: "↩"
        case KeyEquivalent.escape.character: "⎋"
        case " ": "Space"
        default: key.uppercased()
        }
        return modifierPrefix(modifiers) + label
    }
}
