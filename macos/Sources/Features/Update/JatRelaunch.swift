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

    static func schedule(using staged: URL?) throws {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let backup = app.deletingLastPathComponent()
            .appendingPathComponent(".Jat-previous-\(UUID().uuidString).backup", isDirectory: true)
            .appendingPathComponent(app.lastPathComponent, isDirectory: true)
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

    # Keep the installed bundle's directory identity for the Dock. Keep the old executable
    # inside a signed .app so macOS can identify it for helpers that outlive the update.
    if ! /bin/mkdir -p "$backup"; then
        exec /usr/bin/open -n -a "$app"
    fi
    if ! /bin/mv "$app/Contents" "$backup/Contents"; then
        /bin/rmdir "$backup" "${backup%/*}"
        exec /usr/bin/open -n -a "$app"
    fi
    if ! /bin/mv "$staged/Contents" "$app/Contents"; then
        /bin/mv "$backup/Contents" "$app/Contents" && /usr/bin/open -n -a "$app"
        exit 1
    fi
    if ! /usr/bin/open -n -a "$app"; then
        /bin/mv "$app/Contents" "$staged/Contents" &&
            /bin/mv "$backup/Contents" "$app/Contents" && /usr/bin/open -n -a "$app"
        exit 1
    fi
    /bin/rmdir "$staged" 2>/dev/null || true
    """#
}
