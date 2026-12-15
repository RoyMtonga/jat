import SwiftUI

struct SettingsView: View {
    let pane: SettingsWindowController.Pane
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            switch pane {
            case .appearance: AppearanceSettings(model: model)
            case .terminal: TerminalSettings(model: model)
            case .shortcuts: ShortcutSettings(model: model)
            }
        }
        .formStyle(.grouped)
        .frame(width: 570, height: 420)
    }
}

private struct AppearanceSettings: View {
    @ObservedObject var model: SettingsModel
    @AppStorage(TerminalPaneStyle.preferenceKey, store: UserDefaults.ghostty)
    private var paneStyle: TerminalPaneStyle = .rounded
    @State private var showsThemes = false
    @State private var themeSearch = ""
    @State private var pendingTheme: String?
    @FocusState private var themeSearchFocused: Bool

    private var themeName: String {
        model.configuration?.value(.theme) ?? "Default"
    }

    private var visibleThemes: [String] {
        guard !themeSearch.isEmpty else { return model.themes }
        return model.themes.filter { $0.localizedCaseInsensitiveContains(themeSearch) }
    }

    var body: some View {
        Section("Terminal Appearance") {
            LabeledContent("Theme") {
                Button {
                    themeSearch = ""
                    showsThemes.toggle()
                } label: {
                    Label(themeName, systemImage: "chevron.up.chevron.down")
                        .labelStyle(ThemePickerLabelStyle())
                }
                .disabled(model.configuration == nil)
                .popover(isPresented: $showsThemes, arrowEdge: .bottom) {
                    themePicker
                }
            }
            if let config = model.configuration, !config.customColors.isEmpty {
                Text("Custom colors are active.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            SettingsError(model: model, key: .theme)
            LabeledContent("Font size") {
                HStack(spacing: 8) {
                    TextField("Font size", value: Binding(get: { model.fontSize }, set: model.setFontSize),
                              format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden()
                        .frame(width: 58)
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

        Section("Split Panes") {
            LabeledContent("Pane style") {
                Picker("Pane style", selection: $paneStyle) {
                    Text("Rounded").tag(TerminalPaneStyle.rounded)
                    Text("Compact").tag(TerminalPaneStyle.compact)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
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

    private var themePicker: some View {
        VStack(spacing: 8) {
            TextField("Search themes", text: $themeSearch, prompt: Text("Search themes"))
                .textFieldStyle(.roundedBorder)
                .focused($themeSearchFocused)
                .padding([.top, .horizontal])
            List {
                if themeSearch.isEmpty { themeButton("Default", value: "") }
                ForEach(visibleThemes, id: \.self) { theme in
                    themeButton(theme, value: theme)
                }
                if visibleThemes.isEmpty, !themeSearch.isEmpty {
                    Text("No themes found").foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
        }
        .frame(width: 300, height: 310)
        .onAppear { themeSearchFocused = true }
    }

    private func themeButton(_ title: String, value: String) -> some View {
        Button {
            showsThemes = false
            let config = model.configuration
            if !value.isEmpty, let config,
               config.customColors.contains(where: { $0.source == config.file }),
               config.themeOverrideSource(removingLocalColors: true) == nil {
                pendingTheme = value
            } else {
                model.set(.theme, to: value)
            }
        } label: {
            HStack {
                Text(title)
                Spacer()
                if (model.configuration?.value(.theme) ?? "") == value {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Selected")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ThemePickerLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.title
                .lineLimit(1)
            configuration.icon
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct TerminalSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var shellCommand = ""
    @State private var editsCommand = false

    private var configuredCommand: String? { model.configuration?.value(.command) }

    var body: some View {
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
            Text("Shell and folder changes apply to new sessions. An inherited folder takes precedence.")
        }

        Section("Window Restoration") {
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

    var body: some View {
        Section("Keyboard Shortcuts") {
            ForEach(model.shortcuts) { row in
                LabeledContent(row.label) {
                    Text(row.keys ?? "Unassigned")
                        .font(row.keys == nil ? .body : .system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.label)
                .accessibilityValue(row.keys ?? "Unassigned")
            }
        }
        Section {
            Button("Open Configuration…", action: model.openConfiguration)
        }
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
