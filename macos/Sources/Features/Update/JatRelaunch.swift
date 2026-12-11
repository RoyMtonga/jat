import AppKit

enum JatRelaunch {
    private enum Failure: LocalizedError {
        case invalidBundle
        case invalidSignature

        var errorDescription: String? {
            switch self {
            case .invalidBundle: "Choose a separate Jat build with the same bundle identifier."
            case .invalidSignature: "The staged Jat build failed code signature verification."
            }
        }
    }

    static var stagedBuild: URL? {
        let bundle = Bundle.main
        let current = bundle.bundleURL.resolvingSymlinksInPath()
        let configuration = current.deletingLastPathComponent()
        guard configuration.lastPathComponent == "ReleaseLocal" else { return nil }
        var buildDirectory = configuration.deletingLastPathComponent()
        if buildDirectory.lastPathComponent == "Staged" {
            buildDirectory.deleteLastPathComponent()
        }
        guard buildDirectory.lastPathComponent == "build" else { return nil }

        let staged = buildDirectory
            .appendingPathComponent("Updates/ReleaseLocal", isDirectory: true)
            .appendingPathComponent(current.lastPathComponent)
            .resolvingSymlinksInPath()
        guard staged != current, let candidate = Bundle(url: staged),
              candidate.bundleIdentifier == bundle.bundleIdentifier,
              let currentExecutable = bundle.executableURL,
              let candidateExecutable = candidate.executableURL else { return nil }

        let fileManager = FileManager.default
        let signatureResources = "Contents/_CodeSignature/CodeResources"
        let sameResources = fileManager.contentsEqual(
            atPath: current.appendingPathComponent(signatureResources).path,
            andPath: staged.appendingPathComponent(signatureResources).path
        )
        if sameResources && fileManager.contentsEqual(atPath: currentExecutable.path, andPath: candidateExecutable.path) {
            return nil
        }
        return staged
    }

    static func prepareUpdate(from source: URL) throws -> URL {
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let source = source.resolvingSymlinksInPath()
        guard source != current, let identifier = Bundle.main.bundleIdentifier,
              let candidate = Bundle(url: source), candidate.bundleIdentifier == identifier,
              let executable = candidate.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure.invalidBundle
        }
        let staged = current.deletingLastPathComponent()
            .appendingPathComponent(".Jat-update-\(UUID().uuidString).app")
        do {
            try FileManager.default.copyItem(at: source, to: staged)
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            check.arguments = ["--verify", "--deep", "--strict", staged.path]
            check.standardOutput = FileHandle.nullDevice
            check.standardError = FileHandle.nullDevice
            try check.run()
            check.waitUntilExit()
            guard check.terminationStatus == 0 else { throw Failure.invalidSignature }
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    @MainActor static func archivePreviousBuilds() {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let prefix = ".Jat-previous-"
        guard !app.lastPathComponent.hasPrefix(prefix),
              let identifier = Bundle.main.bundleIdentifier else { return }
        let files = FileManager.default
        guard let siblings = try? files.contentsOfDirectory(
            at: app.deletingLastPathComponent(), includingPropertiesForKeys: [.isSymbolicLinkKey]
        ) else { return }
        let running = Set(NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        for previous in siblings where previous.pathExtension == "app" {
            let name = previous.deletingPathExtension().lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  !running.contains(previous.path),
                  (try? previous.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { continue }
            let backup = previous.deletingPathExtension().appendingPathExtension("backup")
            guard !files.fileExists(atPath: backup.path) else { continue }
            do {
                try files.createDirectory(at: backup, withIntermediateDirectories: false)
                try files.moveItem(
                    at: previous.appendingPathComponent("Contents", isDirectory: true),
                    to: backup.appendingPathComponent("ArchivedContents", isDirectory: true)
                )
                // Remove the empty bundle wrapper so Launch Services can't follow its old file identity.
                _ = rmdir(previous.path)
            } catch {
                _ = rmdir(backup.path)
            }
        }
    }

    static func schedule(using staged: URL?) throws {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let backup = app.deletingLastPathComponent()
            .appendingPathComponent(".Jat-previous-\(UUID().uuidString).app")
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", helperScript, "jat-relaunch", String(ProcessInfo.processInfo.processIdentifier),
                            app.path, staged?.path ?? "", backup.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    private static let helperScript = #"""
    pid=$1
    app=$2
    staged=$3
    backup=$4
    attempts=0
    while kill -0 "$pid" 2>/dev/null; do
        attempts=$((attempts + 1))
        [ "$attempts" -lt 600 ] || exit 1
        /bin/sleep 0.1
    done

    if [ -z "$staged" ]; then
        exec /usr/bin/open -n -a "$app"
    fi

    if ! /bin/mv "$app" "$backup"; then
        exec /usr/bin/open -n -a "$app"
    fi
    if ! /bin/mv "$staged" "$app"; then
        /bin/mv "$backup" "$app" && /usr/bin/open -n -a "$app"
        exit 1
    fi
    if ! /usr/bin/open -n -a "$app"; then
        /bin/mv "$app" "$staged" && /bin/mv "$backup" "$app" && /usr/bin/open -n -a "$app"
        exit 1
    fi
    """#
}
