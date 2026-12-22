import AppKit
import GhosttyKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
    enum Pane: String, CaseIterable, Identifiable {
        case appearance, terminal, shortcuts

        static let preferenceKey = "SettingsSelectedPane"

        var title: String { rawValue.capitalized }

        var symbol: String {
            switch self {
            case .appearance: "paintbrush"
            case .terminal: "terminal"
            case .shortcuts: "keyboard"
            }
        }

        var searchTerms: String {
            switch self {
            case .appearance: "appearance interface color scheme light dark auto terminal theme themes font size text panes split comfortable compact"
            case .terminal: "terminal shell command starting folder directory inherit new sessions restore windows tabs"
            case .shortcuts: "shortcuts keyboard keys keybindings window tabs panes navigation sidebar command palette find"
            }
        }

        var id: String { rawValue }
    }

    private let model: SettingsModel

    init(ghostty: Ghostty.App) {
        model = SettingsModel(ghostty: ghostty)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.title = "Settings"
        window.contentMinSize = NSSize(width: 800, height: 600)
        window.setFrameAutosaveName("JatSettings")
        if !window.setFrameUsingName("JatSettings") { window.center() }
        window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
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
}

enum SettingsInterfaceColorScheme: String, CaseIterable, Identifiable {
    case auto, light, dark

    static let preferenceKey = "SettingsInterfaceColorScheme"

    var id: String { rawValue }
    var title: String { rawValue == "auto" ? "Auto" : rawValue.capitalized }

    @MainActor var appearance: NSAppearance? {
        switch self {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor static var systemAppearance: NSAppearance {
        let isDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        return NSAppearance(named: isDark ? .darkAqua : .aqua)!
    }

    @MainActor static func terminalAppearance(config: Ghostty.Config) -> NSAppearance {
        NSAppearance(ghosttyConfig: config) ?? systemAppearance
    }

    @MainActor static var current: Self {
        UserDefaults.ghostty.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .auto
    }

    @MainActor func apply(to application: NSApplication) {
        application.appearance = appearance
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    struct Shortcut: Identifiable {
        enum Group: String, CaseIterable {
            case window, tabs, panes, navigation
            var title: String { rawValue.capitalized }
        }

        let label: String
        let keys: String?
        let group: Group
        var id: String { label }
    }

    struct ThemeOption: Identifiable {
        let name: String
        let value: String
        let background: UInt32?
        let foreground: UInt32?
        let palette: [UInt32]
        let isDark: Bool?

        var id: String { value.isEmpty ? "default" : value }

        static let defaultTheme = ThemeOption(
            name: "Default", value: "", background: nil, foreground: nil, palette: [], isDark: nil
        )

        private init(
            name: String,
            value: String,
            background: UInt32?,
            foreground: UInt32?,
            palette: [UInt32],
            isDark: Bool?
        ) {
            self.name = name
            self.value = value
            self.background = background
            self.foreground = foreground
            self.palette = palette
            self.isDark = isDark
        }

        init(url: URL) {
            name = url.lastPathComponent
            value = url.lastPathComponent
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            var background: UInt32?
            var foreground: UInt32?
            var palette: [Int: UInt32] = [:]

            for line in text.components(separatedBy: .newlines) {
                let pair = line.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                guard pair.count == 2, !pair[0].hasPrefix("#") else { continue }
                if pair[0] == "palette" {
                    let entry = pair[1].split(separator: "=", maxSplits: 1).map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }
                    if entry.count == 2, let index = Int(entry[0]), let value = Self.parseColor(entry[1]) {
                        palette[index] = value
                    }
                } else if let value = Self.parseColor(pair[1]) {
                    if pair[0] == "background" { background = value }
                    if pair[0] == "foreground" { foreground = value }
                }
            }

            self.background = background
            self.foreground = foreground
            self.palette = palette.keys.sorted().compactMap { palette[$0] }
            if let background, let foreground {
                self.isDark = Self.luminance(background) < Self.luminance(foreground)
            } else {
                self.isDark = nil
            }
        }

        private static func parseColor(_ text: String) -> UInt32? {
            let hex = text.trimmingCharacters(in: CharacterSet(charactersIn: "#\" "))
            return hex.count == 6 ? UInt32(hex, radix: 16) : nil
        }

        private static func luminance(_ color: UInt32) -> Double {
            Double((color >> 16) & 0xff) * 0.2126
                + Double((color >> 8) & 0xff) * 0.7152
                + Double(color & 0xff) * 0.0722
        }
    }

    @Published private(set) var configuration: SettingsConfiguration?
    @Published private(set) var shortcuts: [Shortcut] = []
    @Published private(set) var fontSize: Double = 13
    @Published private(set) var interfaceColorScheme = SettingsInterfaceColorScheme.current
    @Published private(set) var restoreWindows = "default"
    @Published private(set) var inheritDirectory = true
    @Published private(set) var errors: [SettingsConfiguration.Key: String] = [:]

    let themes: [ThemeOption]
    private let ghostty: Ghostty.App

    init(ghostty: Ghostty.App) {
        self.ghostty = ghostty
        let resources = ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? Bundle.main.resourceURL?.appendingPathComponent("ghostty", isDirectory: true)
        let directories = [Self.xdgConfig.appendingPathComponent("ghostty/themes"),
                           resources?.appendingPathComponent("themes")].compactMap { $0 }
        var seen = Set<String>()
        var options: [ThemeOption] = []
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
            )) ?? []
            for file in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                guard seen.insert(file.lastPathComponent).inserted else { continue }
                options.append(ThemeOption(url: file))
            }
        }
        themes = options.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
        interfaceColorScheme = .current
        restoreWindows = ghostty.config.windowSaveState
        inheritDirectory = ghostty.config.inheritsWorkingDirectory
        shortcuts = Self.readShortcuts(ghostty.config)
    }

    func openConfiguration() { ghostty.openConfig() }

    func setInterfaceColorScheme(_ scheme: SettingsInterfaceColorScheme) {
        interfaceColorScheme = scheme
        UserDefaults.ghostty.set(scheme.rawValue, forKey: SettingsInterfaceColorScheme.preferenceKey)
        scheme.apply(to: NSApplication.shared)
        for window in NSApplication.shared.windows {
            (window.windowController as? BaseTerminalController)?.syncAppearance()
        }
    }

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
        let actions: [(String, String, Shortcut.Group)] = [
            ("New Tab", "new_tab", .tabs), ("Close Tab", "close_tab", .tabs),
            ("Previous Tab", "previous_tab", .tabs), ("Next Tab", "next_tab", .tabs),
            ("Split Right", "new_split:right", .panes), ("Split Down", "new_split:down", .panes),
            ("Previous Split", "goto_split:previous", .panes), ("Next Split", "goto_split:next", .panes),
            ("Zoom Split", "toggle_split_zoom", .panes), ("Find", "start_search", .navigation),
            ("Command Palette", "toggle_command_palette", .navigation),
        ]
        var rows = actions.map { label, action, group in
            if let shortcut = config.keyboardShortcut(for: action) {
                return Shortcut(label: label, keys: Self.keys(shortcut.key.character, modifiers: shortcut.modifiers), group: group)
            }
            if let trigger = config.keybindTrigger(for: action), trigger.tag == GHOSTTY_TRIGGER_PHYSICAL,
               let key = Ghostty.Input.Key(cKey: trigger.key.physical) {
                let modifiers = EventModifiers(nsFlags: Ghostty.eventModifierFlags(mods: trigger.mods))
                return Shortcut(label: label, keys: Self.modifierPrefix(modifiers) + key.rawValue.uppercased(), group: group)
            }
            return Shortcut(label: label, keys: nil, group: group)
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
            rows.append(Shortcut(label: label, keys: key.map { Self.keys($0, modifiers: modifiers) }, group: .window))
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
