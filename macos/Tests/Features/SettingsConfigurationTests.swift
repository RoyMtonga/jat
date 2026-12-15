import Foundation
import Testing
@testable import Ghostty

struct SettingsConfigurationTests {
    @Test func themeChangePreservesCustomColorsAndUnrelatedLines() {
        let original = """
        # Keep this comment
        theme = Nord
        palette = 0=#111111
        background = #141414
        keybind = cmd+t=new_tab
        config-file = ?local.ghostty

        """
        let edited = SettingsConfiguration.replacing(
            .theme, with: "Nord Light", in: original, disableLocalColors: true
        )
        #expect(edited == """
        # Keep this comment
        theme = Nord Light
        # Jat custom color: palette = 0=#111111
        # Jat custom color: background = #141414
        keybind = cmd+t=new_tab
        config-file = ?local.ghostty

        """)
    }

    @Test func includesOverrideEditableFileEvenWhenItHasNoAssignment() throws {
        try withConfigFiles { config, included in
            try "config-file = ?\"\(included.lastPathComponent)\"\n".write(
                to: config, atomically: true, encoding: .utf8
            )
            try """
            theme = Nord Light
            background = #141414
            """.write(to: included, atomically: true, encoding: .utf8)
            let settings = SettingsConfiguration(file: config, roots: [config])
            #expect(settings.value(.theme) == "Nord Light")
            #expect(settings.overrideSource(for: .theme) == included.resolvingSymlinksInPath().path)
            #expect(settings.themeOverrideSource(removingLocalColors: true) == included.resolvingSymlinksInPath().path)
            #expect(throws: SettingsConfiguration.Failure.self) {
                try settings.edit(.theme, value: "Nord", disableLocalColors: false)
            }
        }
    }

    @Test func editDoesNotOverwriteAnExternalChange() throws {
        try withConfigFiles { config, _ in
            try "font-size = 12\n".write(to: config, atomically: true, encoding: .utf8)
            let settings = SettingsConfiguration(file: config, roots: [config])
            let edit = try settings.edit(.fontSize, value: "14", disableLocalColors: false)
            try "font-size = 16\n".write(to: config, atomically: true, encoding: .utf8)
            #expect(throws: SettingsConfiguration.Failure.self) { try edit.commit() }
            #expect(try String(contentsOf: config, encoding: .utf8) == "font-size = 16\n")
        }
    }

    @Test func emptyEditableRootCanOverrideEarlierConfiguration() throws {
        try withConfigFiles { config, earlier in
            try "window-save-state = never\n".write(to: earlier, atomically: true, encoding: .utf8)
            try "".write(to: config, atomically: true, encoding: .utf8)
            let settings = SettingsConfiguration(file: config, roots: [earlier, config])
            #expect(settings.overrideSource(for: .restoreWindows) == nil)
            let edit = try settings.edit(.restoreWindows, value: "always", disableLocalColors: false)
            try edit.commit()
            #expect(try String(contentsOf: config, encoding: .utf8) == "window-save-state = always\n")
            #expect(try String(contentsOf: earlier, encoding: .utf8) == "window-save-state = never\n")
        }
    }

    private func withConfigFiles(_ body: (URL, URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("config.ghostty"), folder.appendingPathComponent("included colors.ghostty"))
    }
}
