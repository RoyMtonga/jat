import Foundation

/// Edits the options exposed in Settings while retaining the user's config as source text.
struct SettingsConfiguration {
    enum Key: String, Hashable {
        case theme
        case fontSize = "font-size"
        case command
        case directory = "working-directory"
        case inheritDirectory = "window-inherit-working-directory"
        case restoreWindows = "window-save-state"
    }

    struct Assignment {
        let key: String
        let value: String
        let source: URL?
    }

    enum Failure: LocalizedError {
        case noConfig
        case overridden(String)
        case changedOnDisk
        case invalidValue
        case validation(String)

        var errorDescription: String? {
            switch self {
            case .noConfig: "Jat couldn’t locate the configuration file."
            case .overridden(let source): "This setting is controlled by \(source)."
            case .changedOnDisk: "The configuration changed on disk. Reload it and try again."
            case .invalidValue: "Enter a valid value on a single line."
            case .validation(let message): message
            }
        }
    }

    let file: URL
    let assignments: [Assignment]
    private let laterAssignments: ArraySlice<Assignment>

    init(file: URL, roots: [URL], arguments: [String] = []) {
        self.file = file.resolvingSymlinksInPath()
        var assignments: [Assignment] = []
        var editBoundary = 0
        for root in roots {
            assignments += Self.readAssignments(at: root)
            if root.resolvingSymlinksInPath() == self.file { editBoundary = assignments.count }
        }
        assignments += arguments.prefix { $0 != "-e" }.compactMap { argument in
            guard argument.hasPrefix("--") else { return nil }
            return Self.assignment(in: String(argument.dropFirst(2)), source: nil)
        }
        var visited = Set<URL>()
        var index = 0
        while index < assignments.count {
            let item = assignments[index]
            index += 1
            guard item.key == "config-file", !item.value.isEmpty else { continue }
            let path = item.value.hasPrefix("?") ? String(item.value.dropFirst()) : item.value
            let expanded = (Self.unquoted(path) as NSString).expandingTildeInPath
            let parent = item.source?.deletingLastPathComponent()
                ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            let include = URL(fileURLWithPath: expanded, relativeTo: parent)
                .standardizedFileURL.resolvingSymlinksInPath()
            guard visited.insert(include).inserted else { continue }
            assignments += Self.readAssignments(at: include)
        }
        self.assignments = assignments
        self.laterAssignments = assignments.dropFirst(editBoundary)
    }

    func value(_ key: Key) -> String? {
        assignments.last { $0.key == key.rawValue }.map(\.value).flatMap { $0.isEmpty ? nil : $0 }
    }

    func overrideSource(for key: Key) -> String? {
        // An assignment in a later file or on the command line wins even if no primary entry exists.
        laterAssignments.last { $0.key == key.rawValue }.map(Self.sourceName)
    }

    var customColors: [Assignment] {
        assignments.filter { Self.isThemeColor($0.key) && !$0.value.isEmpty }
    }

    func themeOverrideSource(removingLocalColors: Bool) -> String? {
        customColors.first { !removingLocalColors || $0.source != file }.map(Self.sourceName)
    }

    func edit(_ key: Key, value: String, disableLocalColors: Bool) throws -> Edit {
        guard !value.contains(where: \.isNewline), !value.contains("\0") else { throw Failure.invalidValue }
        if let source = overrideSource(for: key) { throw Failure.overridden(source) }
        let original = try String(contentsOf: file, encoding: .utf8)
        let updated = Self.replacing(key, with: value, in: original, disableLocalColors: disableLocalColors)
        return Edit(file: file, original: original, updated: updated)
    }

    struct Edit {
        let file: URL
        let original: String
        let updated: String

        func commit() throws {
            guard try String(contentsOf: file, encoding: .utf8) == original else {
                throw Failure.changedOnDisk
            }
            try updated.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    static func replacing(_ key: Key, with value: String, in text: String, disableLocalColors: Bool) -> String {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: newline)
        if lines.last == "" { lines.removeLast() }
        var settingIndex: Int?
        for index in lines.indices {
            guard let item = assignment(in: lines[index], source: nil) else { continue }
            if item.key == key.rawValue { settingIndex = index }
            if disableLocalColors && isThemeColor(item.key) {
                lines[index] = "# Jat custom color: " + lines[index]
            }
        }
        let setting = "\(key.rawValue) = \(value)"
        if let settingIndex {
            lines[settingIndex] = setting
        } else {
            lines.append(setting)
        }
        return lines.joined(separator: newline) + newline
    }

    static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.first == "\"", value.last == "\"" else { return value }
        return String(value.dropFirst().dropLast())
    }

    static func readAssignments(at url: URL) -> [Assignment] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let source = url.resolvingSymlinksInPath()
        return text.components(separatedBy: .newlines).compactMap { assignment(in: $0, source: source) }
    }

    private static func assignment(in line: String, source: URL?) -> Assignment? {
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.hasPrefix("#"), !key.isEmpty else { return nil }
        let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return Assignment(key: key, value: value, source: source)
    }

    private static func sourceName(_ assignment: Assignment) -> String {
        assignment.source?.path ?? "a launch argument"
    }

    private static func isThemeColor(_ key: String) -> Bool {
        switch key {
        case "palette", "background", "foreground", "cursor-color", "cursor-text",
             "selection-background", "selection-foreground", "bold-color":
            true
        default:
            false
        }
    }
}
