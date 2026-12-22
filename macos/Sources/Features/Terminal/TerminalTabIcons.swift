import AppKit
import ImageIO

actor TerminalTabIcons {
    static let shared = TerminalTabIcons()

    private static let candidates = [
        ".jat/icon.png",
        "icon.svg", "favicon.svg", "public/favicon.svg", "public/icon.svg",
        "app/icon.svg", "app/favicon.svg", "src/app/icon.svg", "src/app/favicon.svg",
        "static/favicon.svg",
        "favicon.ico", "favicon.png",
        "public/favicon.ico", "public/favicon.png",
        "app/favicon.ico", "app/icon.png",
        "src/app/favicon.ico", "src/app/icon.png",
        "static/favicon.ico", "static/favicon.png"
    ]

    struct Icon: Sendable {
        let image: CGImage
        let usesSystemTint: Bool
    }

    private struct Entry {
        let icon: Icon?
        let expires: ContinuousClock.Instant
    }

    private var cache: [URL: Entry] = [:]

    func images(for directories: Set<String>) async -> [String: Icon] {
        let now = ContinuousClock.now
        cache = cache.filter { $0.value.expires > now }
        if cache.count > 256 { cache.removeAll(keepingCapacity: true) }

        var images: [String: Icon] = [:]
        for path in directories where path.hasPrefix("/") {
            if Task.isCancelled { break }
            let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            let root = repositoryRoot(from: directory) ?? directory
            if cache[root] == nil {
                let icon = await loadIcon(in: root)
                cache[root] = Entry(icon: icon, expires: now.advanced(by: .seconds(15)))
            }
            images[path] = cache[root]?.icon
        }
        return images
    }

    private func repositoryRoot(from directory: URL) -> URL? {
        var current = directory
        while true {
            // Worktrees and submodules use a .git file instead of a directory.
            if FileManager.default.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return current
            }
            let parent = current.deletingLastPathComponent()
            guard !parent.path.isEmpty, parent.path != current.path else { return nil }
            current = parent
        }
    }

    private func loadIcon(in root: URL) async -> Icon? {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for candidate in Self.candidates {
            let url = root.appendingPathComponent(candidate).resolvingSymlinksInPath()
            guard url.path.hasPrefix(prefix),
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true,
                  let size = info.fileSize, size > 0, size <= 2 * 1024 * 1024 else { continue }

            if url.pathExtension.lowercased() == "svg" {
                if let data = try? Data(contentsOf: url),
                   let icon = await Self.rasterizeSVG(data) {
                    return icon
                }
                continue
            }

            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }

            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 48
            ] as CFDictionary
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) {
                return Icon(image: image, usesSystemTint: false)
            }
        }
        return nil
    }

    @MainActor
    private static func rasterizeSVG(_ data: Data) -> Icon? {
        guard let vector = NSImage(data: data),
              vector.size.width.isFinite, vector.size.height.isFinite,
              vector.size.width > 0, vector.size.height > 0 else { return nil }

        let length = 48
        guard let context = CGContext(
            data: nil, width: length, height: length, bitsPerComponent: 8, bytesPerRow: length * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let scale = CGFloat(length) / max(vector.size.width, vector.size.height)
        let width = vector.size.width * scale
        let height = vector.size.height * scale
        let rect = CGRect(x: (CGFloat(length) - width) / 2, y: (CGFloat(length) - height) / 2,
                          width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.clear(CGRect(x: 0, y: 0, width: length, height: length))
        vector.draw(in: rect)

        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self),
              let image = context.makeImage() else { return nil }
        let offsets = stride(from: 0, to: length * length * 4, by: 4)
        guard offsets.contains(where: { pixels[$0 + 3] > 0 }) else { return nil }

        // AppKit's SVG renderer doesn't apply the browser's color scheme media query.
        let markup = String(decoding: data, as: UTF8.self)
        let usesSystemTint = markup.contains("prefers-color-scheme") && markup.contains("currentColor")
            && isMonochrome(pixels, length: length)
        return Icon(image: image, usesSystemTint: usesSystemTint)
    }

    private static func isMonochrome(_ pixels: UnsafePointer<UInt8>, length: Int) -> Bool {
        var reference: [Int]?
        for offset in stride(from: 0, to: length * length * 4, by: 4) {
            let alpha = Int(pixels[offset + 3])
            guard alpha >= 64 else { continue }
            let color = (0..<3).map { Int(pixels[offset + $0]) * 255 / alpha }
            if let reference {
                if zip(color, reference).contains(where: { abs($0.0 - $0.1) > 5 }) { return false }
            } else {
                reference = color
            }
        }
        return reference != nil
    }
}
