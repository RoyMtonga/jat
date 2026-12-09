import Darwin
import Foundation
import os

extension TerminalGit {
    struct HighlightSource: Sendable {
        let before: String?
        let after: String?
        let workingTree: Bool
    }

    private struct Blob: Sendable {
        let id: String
        let size: Int

        init?(_ header: Substring) {
            let fields = header.split(separator: " ")
            guard fields.count == 3, fields[1] == "blob", let size = Int(fields[2]),
                  (0...TerminalGitSyntax.byteLimit).contains(size) else { return nil }
            id = String(fields[0])
            self.size = size
        }
    }

    private typealias Tokens = [Int: [TerminalGitSyntax.Token]]

    private final class HighlightedBlob {
        let tokens: Tokens
        init(_ tokens: Tokens) { self.tokens = tokens }
    }

    private static let highlightedBlobs = OSAllocatedUnfairLock(initialState: makeHighlightCache())
    static let highlightBatchSize = 8

    private static func makeHighlightCache() -> NSCache<NSString, HighlightedBlob> {
        let cache = NSCache<NSString, HighlightedBlob>()
        cache.countLimit = 96
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }

    static func highlightFiles(_ files: [TerminalGitPatch.File], source: HighlightSource,
                               in root: String) throws -> [TerminalGitPatch.File] {
        func object(_ path: String?, at revision: String?) -> String? {
            guard let path, let revision, TerminalGitSyntax.supports(path) else { return nil }
            return "\(revision):\(path)"
        }
        let requests = files.map { file in
            (old: object(file.oldPath, at: source.before),
             new: object(file.newPath, at: source.workingTree ? nil : source.after))
        }
        let objects = Array(Set(requests.flatMap { [$0.old, $0.new].compactMap { $0 } })).sorted()
        let blobs = try blobInfo(objects, in: root)

        func cacheKey(_ blob: Blob, path: String) -> NSString {
            "\(blob.id):\((path as NSString).pathExtension.lowercased())" as NSString
        }

        var needed: Set<String> = []
        var tokensByKey: [String: Tokens] = [:]
        for (file, request) in zip(files, requests) {
            for (object, path) in [(request.old, file.oldPath), (request.new, file.newPath)] {
                guard let object, let path, let blob = blobs[object] else { continue }
                let key = cacheKey(blob, path: path)
                if let cached = highlightedBlobs.withLock({ $0.object(forKey: key) }) {
                    tokensByKey[key as String] = cached.tokens
                } else {
                    needed.insert(blob.id)
                }
            }
        }
        let contents = try blobContents(needed.sorted(), in: root)

        func tokens(_ object: String?, path: String?) -> Tokens {
            guard let object, let path, let blob = blobs[object] else { return [:] }
            let key = cacheKey(blob, path: path)
            if let cached = tokensByKey[key as String] { return cached }
            guard let data = contents[blob.id] else { return [:] }
            let result = TerminalGitSyntax.highlight(String(data: data, encoding: .utf8), path: path)
            let cost = data.count + result.values.reduce(0) { $0 + 48 + $1.count * 32 }
            highlightedBlobs.withLock { $0.setObject(HighlightedBlob(result), forKey: key, cost: cost) }
            tokensByKey[key as String] = result
            return result
        }

        return try zip(files, requests).map { file, request in
            try checkReadCancellation()
            var file = file
            guard !file.hunks.isEmpty else { return file }
            let old = tokens(request.old, path: file.oldPath)
            let new = source.workingTree ? workingTokens(file.newPath, in: root) : tokens(request.new, path: file.newPath)
            for hunk in file.hunks.indices {
                for index in file.hunks[hunk].lines.indices {
                    let line = file.hunks[hunk].lines[index]
                    file.hunks[hunk].lines[index].oldTokens = line.old.flatMap { old[$0] } ?? []
                    file.hunks[hunk].lines[index].tokens = line.new.flatMap { new[$0] } ?? []
                }
            }
            return file
        }
    }

    private static func workingTokens(_ path: String?, in root: String) -> Tokens {
        guard let path, TerminalGitSyntax.supports(path) else { return [:] }
        let file = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(path)
        guard file.path.hasPrefix(root + "/"), file.resolvingSymlinksInPath().path == file.path,
              let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= TerminalGitSyntax.byteLimit,
              let handle = try? FileHandle(forReadingFrom: file) else { return [:] }
        defer { try? handle.close() }
        let data = try? handle.read(upToCount: TerminalGitSyntax.byteLimit + 1)
        return TerminalGitSyntax.highlight(data.flatMap { String(data: $0, encoding: .utf8) }, path: path)
    }

    private static func blobInfo(_ objects: [String], in root: String) throws -> [String: Blob] {
        guard !objects.isEmpty else { return [:] }
        if let result = try batchObjects(objects, arguments: ["cat-file", "--batch-check", "-Z"], in: root) {
            let headers = String(decoding: result, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
            return Dictionary(uniqueKeysWithValues: zip(objects, headers).compactMap { object, header in
                Blob(header).map { (object, $0) }
            })
        }
        // Older system Git versions lack NUL-terminated batch output.
        var blobs: [String: Blob] = [:]
        for object in objects {
            try checkReadCancellation()
            guard let hash = try? git(["rev-parse", "--verify", object], in: root),
                  let size = try? git(["cat-file", "-s", object], in: root) else { continue }
            let id = String(decoding: hash, as: UTF8.self).trimmingCharacters(in: .newlines)
            let length = String(decoding: size, as: UTF8.self).trimmingCharacters(in: .newlines)
            blobs[object] = Blob("\(id) blob \(length)"[...])
        }
        return blobs
    }

    private static func blobContents(_ ids: [String], in root: String) throws -> [String: Data] {
        guard !ids.isEmpty else { return [:] }
        if let batch = try batchObjects(ids, arguments: ["cat-file", "--batch", "-Z"], in: root) {
            var contents: [String: Data] = [:]
            var cursor = batch.startIndex
            for id in ids {
                guard let separator = batch[cursor...].firstIndex(of: 0) else { break }
                let header = String(decoding: batch[cursor..<separator], as: UTF8.self)
                cursor = separator + 1
                guard let blob = Blob(header[...]), blob.id == id,
                      blob.size < batch.endIndex - cursor, batch[cursor + blob.size] == 0 else { break }
                contents[id] = Data(batch[cursor..<(cursor + blob.size)])
                cursor += blob.size + 1
            }
            return contents
        }
        var contents: [String: Data] = [:]
        for id in ids {
            try checkReadCancellation()
            let result = try command(["cat-file", "blob", id], in: root, readOnly: true,
                                     outputLimit: TerminalGitSyntax.byteLimit)
            if result.succeeded, !result.stdoutTruncated { contents[id] = result.stdout }
        }
        return contents
    }

    private static func batchObjects(_ objects: [String], arguments: [String], in root: String) throws -> Data? {
        // An unlinked input file avoids blocking while the child writes to stdout.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("jat-git-batch.XXXXXX")
        var name = temporary.path.utf8CString
        let fd = mkstemp(&name)
        guard fd >= 0 else { return nil }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = name.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map { unlink($0) }
        }
        defer { try? input.close() }
        try input.write(contentsOf: Data((objects.joined(separator: "\0") + "\0").utf8))
        try input.seek(toOffset: 0)
        let result = try command(arguments, in: root, readOnly: true, input: input)
        try checkReadCancellation()
        return result.succeeded && !result.stdoutTruncated ? result.stdout : nil
    }
}
