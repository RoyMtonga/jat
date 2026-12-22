import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @AppStorage(SettingsWindowController.Pane.preferenceKey, store: UserDefaults.ghostty)
    private var selectedPaneRawValue = SettingsWindowController.Pane.appearance.rawValue
    @State private var searchText = ""

    private var selectedPane: SettingsWindowController.Pane {
        SettingsWindowController.Pane(rawValue: selectedPaneRawValue) ?? .appearance
    }

    private var selection: Binding<SettingsWindowController.Pane?> {
        Binding(
            get: { selectedPane },
            set: { if let pane = $0 { selectedPaneRawValue = pane.rawValue } }
        )
    }

    private var visiblePanes: [SettingsWindowController.Pane] {
        guard !searchText.isEmpty else { return SettingsWindowController.Pane.allCases }
        return SettingsWindowController.Pane.allCases.filter {
            $0.searchTerms.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search Settings", text: $searchText)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Search Settings")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 8)

                List(selection: selection) {
                    Section("Settings") {
                        ForEach(visiblePanes) { pane in
                            Label(pane.title, systemImage: pane.symbol)
                                .tag(pane)
                        }
                    }
                    if visiblePanes.isEmpty {
                        Text("No settings found")
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.sidebar)
            }
            .navigationTitle("Settings")
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 260)
        } detail: {
            NavigationStack {
                page(for: selectedPane)
                    .navigationTitle(selectedPane.title)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 800, minHeight: 600)
    }

    @ViewBuilder
    private func page(for pane: SettingsWindowController.Pane) -> some View {
        switch pane {
        case .appearance:
            AppearanceSettings(model: model)
        case .terminal:
            TerminalSettings(model: model)
        case .shortcuts:
            ShortcutSettings(model: model)
        }
    }
}

private struct AppearanceSettings: View {
    @ObservedObject var model: SettingsModel
    @AppStorage(TerminalPaneStyle.preferenceKey, store: UserDefaults.ghostty)
    private var paneStyle: TerminalPaneStyle = .rounded
    @State private var pendingTheme: String?

    private var themeName: String {
        model.configuration?.value(.theme) ?? "Default"
    }

    var body: some View {
        Form {
            Section("Interface") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(SettingsInterfaceColorScheme.allCases) { scheme in
                        InterfaceSchemeCard(
                            scheme: scheme,
                            isSelected: model.interfaceColorScheme == scheme
                        ) {
                            model.setInterfaceColorScheme(scheme)
                        }
                    }
                }

                Text("Auto follows macOS. Light and Dark change Jat’s interface; terminal colors remain controlled by Ghostty.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Terminal Theme") {
                NavigationLink {
                    ThemeBrowserSettings(model: model, onSelect: selectTheme)
                } label: {
                    LabeledContent("Theme") {
                        HStack(spacing: 8) {
                            Text(themeName)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .disabled(model.configuration == nil)

                if let config = model.configuration, !config.customColors.isEmpty {
                    Label("Custom colors are active.", systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                SettingsError(model: model, key: .theme)
            }

            Section("Text") {
                LabeledContent("Font size") {
                    HStack(spacing: 8) {
                        TextField("Font size", value: Binding(
                            get: { model.fontSize },
                            set: model.setFontSize
                        ), format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden()
                        .frame(width: 64)

                        Text("pt").foregroundStyle(.secondary)
                        Stepper("Font size", onIncrement: {
                            model.setFontSize(model.fontSize + 1)
                        }, onDecrement: {
                            if model.fontSize > 1 { model.setFontSize(model.fontSize - 1) }
                        })
                        .labelsHidden()
                    }
                    .disabled(model.configuration == nil)
                }
                SettingsError(model: model, key: .fontSize)
            }

            Section("Panes") {
                Picker("Pane style", selection: $paneStyle) {
                    Label("Comfortable", systemImage: "rectangle.split.2x1")
                        .tag(TerminalPaneStyle.rounded)
                    Label("Compact", systemImage: "rectangle.split.2x1.fill")
                        .tag(TerminalPaneStyle.compact)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Pane style")
            }
        }
        .formStyle(.grouped)
        .alert("Use the theme’s colors?", isPresented: Binding(
            get: { pendingTheme != nil }, set: { if !$0 { pendingTheme = nil } }
        ), presenting: pendingTheme) { theme in
            Button("Use Theme") {
                model.set(.theme, to: theme, disableLocalColors: true)
                pendingTheme = nil
            }
            Button("Cancel", role: .cancel) { pendingTheme = nil }
        } message: { _ in
            Text("Jat will keep your custom color values as comments in the configuration file.")
        }
    }

    private func selectTheme(_ theme: String) {
        guard !theme.isEmpty,
              let config = model.configuration,
              config.customColors.contains(where: { $0.source == config.file }),
              config.themeOverrideSource(removingLocalColors: true) == nil else {
            model.set(.theme, to: theme)
            return
        }
        pendingTheme = theme
    }
}

private struct ThemeBrowserSettings: View {
    @ObservedObject var model: SettingsModel
    let onSelect: (String) -> Void
    @State private var searchText = ""
    @State private var filter: Filter = .all

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case dark = "Dark"
        case light = "Light"
        var id: String { rawValue }
    }

    private var selectedTheme: String { model.configuration?.value(.theme) ?? "" }

    private var themes: [SettingsModel.ThemeOption] {
        let defaultTheme = SettingsModel.ThemeOption.defaultTheme
        let matches = model.themes.filter { theme in
            let matchesSearch = searchText.isEmpty || theme.name.localizedCaseInsensitiveContains(searchText)
            let matchesFilter = switch filter {
            case .all: true
            case .dark: theme.isDark == true
            case .light: theme.isDark == false
            }
            return matchesSearch && matchesFilter
        }
        let matchesDefault = searchText.isEmpty || "Default".localizedCaseInsensitiveContains(searchText)
        return (matchesDefault && filter == .all ? [defaultTheme] : []) + matches
    }

    private let columns = [GridItem(.adaptive(minimum: 145), spacing: 12)]

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Color Themes")
                    .font(.headline)
                Spacer()
                Text("\(themes.count) themes")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search themes…", text: $searchText)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Search terminal themes")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

                Picker("Theme appearance", selection: $filter) {
                    ForEach(Filter.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }

            if themes.isEmpty {
                Text("No themes match “\(searchText)”.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(themes) { theme in
                            ThemeCard(theme: theme, isSelected: selectedTheme == theme.value) {
                                onSelect(theme.value)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .navigationTitle("Terminal Themes")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct InterfaceSchemeCard: View {
    let scheme: SettingsInterfaceColorScheme
    let isSelected: Bool
    let action: () -> Void

    private var previews: [Bool] {
        switch scheme {
        case .auto: [false, true]
        case .light: [false]
        case .dark: [true]
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                HStack(spacing: 1) {
                    ForEach(Array(previews.enumerated()), id: \.offset) { _, dark in
                        SchemePreviewPane(dark: dark)
                    }
                }
                .frame(height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                }

                HStack(spacing: 4) {
                    Text(scheme.title)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.callout)
                .lineLimit(1)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                                  lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Use the \(scheme.title.lowercased()) interface color scheme")
        .accessibilityLabel("\(scheme.title) interface color scheme")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SchemePreviewPane: View {
    let dark: Bool

    private var background: Color {
        dark ? Color(red: 0.12, green: 0.12, blue: 0.13) : Color(red: 0.98, green: 0.98, blue: 0.99)
    }

    private var primary: Color {
        dark ? Color.white.opacity(0.88) : Color.black.opacity(0.75)
    }

    private var secondary: Color {
        dark ? Color.white.opacity(0.36) : Color.black.opacity(0.2)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                Circle().fill(Color(red: 0.95, green: 0.38, blue: 0.34))
                Circle().fill(Color(red: 0.96, green: 0.72, blue: 0.26))
                Circle().fill(Color(red: 0.34, green: 0.76, blue: 0.38))
                Spacer(minLength: 0)
            }
            .frame(height: 5)
            HStack(alignment: .top, spacing: 5) {
                RoundedRectangle(cornerRadius: 1.5).fill(secondary).frame(width: 10)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(primary).frame(height: 3)
                    Capsule().fill(secondary).frame(width: 25, height: 3)
                    Capsule().fill(secondary).frame(width: 18, height: 3)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .accessibilityHidden(true)
    }
}

private struct ThemeCard: View {
    let theme: SettingsModel.ThemeOption
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(color(theme.background, fallback: Color(nsColor: .textBackgroundColor)))
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) {
                            ForEach(0..<3) { _ in
                                Circle().fill(color(theme.foreground, fallback: Color.secondary).opacity(0.45))
                                    .frame(width: 5, height: 5)
                            }
                            Spacer()
                        }
                        Text("~/  git status")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(color(theme.foreground, fallback: Color.primary))
                            .lineLimit(1)
                        HStack(spacing: 3) {
                            ForEach(Array(theme.palette.prefix(8).enumerated()), id: \.offset) { item in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(color(item.element, fallback: .accentColor))
                                    .frame(height: 5)
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(height: 76)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08),
                                      lineWidth: isSelected ? 2 : 1)
                }

                HStack(spacing: 5) {
                    Text(theme.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Selected")
                    }
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(theme.name)
        .accessibilityLabel("\(theme.name) terminal theme\(isSelected ? ", selected" : "")")
    }

    private func color(_ value: UInt32?, fallback: Color) -> Color {
        guard let value else { return fallback }
        return Color(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }
}

private struct TerminalSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var shellCommand = ""
    @State private var editsCommand = false

    private var configuredCommand: String? { model.configuration?.value(.command) }

    var body: some View {
        Form {
            Section {
                LabeledContent("Shell") {
                    Picker("Shell", selection: Binding(
                        get: { editsCommand || configuredCommand != nil },
                        set: { custom in
                            editsCommand = custom
                            if !custom { model.set(.command, to: "") }
                        }
                    )) {
                        Text("Login Shell").tag(false)
                        Text("Custom Command").tag(true)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.configuration == nil)
                }
                if editsCommand || configuredCommand != nil {
                    LabeledContent("Command") {
                        HStack(spacing: 8) {
                            TextField("Shell command", text: $shellCommand, prompt: Text("/bin/zsh"))
                                .labelsHidden()
                                .frame(minWidth: 155)
                                .onSubmit(saveCommand)
                            Button("Apply", action: saveCommand)
                                .disabled(shellCommand.trimmingCharacters(in: .whitespaces).isEmpty
                                          || shellCommand == configuredCommand)
                        }
                    }
                }
                SettingsError(model: model, key: .command)

                LabeledContent("Starting folder") {
                    HStack(spacing: 8) {
                        Text(folderLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .help(folderLabel)
                        Menu("Choose…") {
                            Button("Choose Folder…", action: chooseFolder)
                            Divider()
                            Button("Home Folder") { model.set(.directory, to: "home") }
                            Button("Use Default") { model.set(.directory, to: "") }
                        }
                        .fixedSize()
                        .disabled(model.configuration == nil)
                    }
                }
                SettingsError(model: model, key: .directory)

                Toggle("Inherit folder from the current terminal", isOn: Binding(
                    get: { model.inheritDirectory },
                    set: { model.set(.inheritDirectory, to: String($0)) }
                ))
                .disabled(model.configuration == nil)
                SettingsError(model: model, key: .inheritDirectory)
            } header: {
                Text("New Sessions")
            } footer: {
                Text("Shell and folder choices apply to new sessions. An inherited folder takes precedence.")
            }

            Section("Window & Tabs") {
                Picker("Restore windows and tabs", selection: Binding(
                    get: { model.restoreWindows },
                    set: { model.set(.restoreWindows, to: $0) }
                )) {
                    Text("System Default").tag("default")
                    Text("Always").tag("always")
                    Text("Never").tag("never")
                }
                .disabled(model.configuration == nil)
                SettingsError(model: model, key: .restoreWindows)
            }
        }
        .formStyle(.grouped)
        .onAppear { shellCommand = configuredCommand ?? "" }
        .onChange(of: configuredCommand) { shellCommand = $0 ?? "" }
    }

    private var folderLabel: String {
        switch model.configuration?.value(.directory) {
        case nil: "Default"
        case "home": "Home Folder"
        case "inherit": "Launch Folder"
        case .some(let path): SettingsConfiguration.unquoted(path)
        }
    }

    private func saveCommand() {
        let command = shellCommand.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return }
        model.set(.command, to: command)
    }

    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            model.set(.directory, to: "\"" + url.path + "\"")
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var searchText = ""

    private var groups: [String] { SettingsModel.Shortcut.Group.allCases.map(\.title) }

    private func shortcuts(in group: String) -> [SettingsModel.Shortcut] {
        model.shortcuts.filter { shortcut in
            shortcut.group.title == group && (searchText.isEmpty ||
                "\(shortcut.label) \(shortcut.keys ?? "") \(shortcut.group.title)"
                    .localizedCaseInsensitiveContains(searchText))
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Filter Shortcuts…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Text("Shortcuts are read from your current configuration.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(groups, id: \.self) { group in
                let rows = shortcuts(in: group)
                if !rows.isEmpty {
                    Section(group) {
                        ForEach(rows) { row in
                            LabeledContent(row.label) {
                                Text(row.keys ?? "Unassigned")
                                    .font(.system(.body, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.label)
                            .accessibilityValue(row.keys ?? "Unassigned")
                        }
                    }
                }
            }

            if model.shortcuts.allSatisfy({ shortcuts(in: $0.group.title).isEmpty }) {
                Text(searchText.isEmpty ? "No shortcuts are available." : "No shortcuts match “\(searchText)”.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }

            Section {
                Button("Open Configuration…", action: model.openConfiguration)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SettingsError: View {
    @ObservedObject var model: SettingsModel
    let key: SettingsConfiguration.Key

    var body: some View {
        if let error = model.errors[key] {
            VStack(alignment: .leading, spacing: 5) {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open Configuration…", action: model.openConfiguration)
                    .controlSize(.small)
            }
        }
    }
}
