import Foundation

struct TerminalGitPatch {
    struct Line: Equatable {
        enum Kind { case context, addition, deletion, note }
        let kind: Kind
        let old: Int?
        let new: Int?
        let text: String
        var tokens: [TerminalGitSyntax.Token] = []
        var oldTokens: [TerminalGitSyntax.Token] = []
    }

    struct Row {
        let left: Line?
        let right: Line?
    }

    struct Hunk {
        let header: String
        var lines: [Line] = []

        var splitRows: [Row] {
            var rows: [Row] = []
            var removed: [Line] = []
            var added: [Line] = []
            func flush() {
                for index in 0..<max(removed.count, added.count) {
                    rows.append(.init(left: index < removed.count ? removed[index] : nil,
                                      right: index < added.count ? added[index] : nil))
                }
                removed.removeAll(keepingCapacity: true)
                added.removeAll(keepingCapacity: true)
            }
            for line in lines {
                switch line.kind {
                case .deletion: removed.append(line)
                case .addition: added.append(line)
                case .context, .note:
                    flush()
                    rows.append(.init(left: line, right: line))
                }
            }
            flush()
            return rows
        }
    }

    struct File: Identifiable {
        let id: Int
        var oldPath: String?
        var newPath: String?
        var title: String
        var hunks: [Hunk] = []
        var notes: [String] = []
        var additions = 0
        var deletions = 0
        var path: String { newPath ?? oldPath ?? title }
    }

    var files: [File] = []

    init(_ patch: String, path: String? = nil) {
        var oldLine = 0
        var newLine = 0
        var oldRemaining = 0
        var newRemaining = 0
        var lines = patch.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let untracked = !lines.isEmpty && lines.allSatisfy { $0.hasPrefix("+") }
        if untracked {
            files.append(.init(id: 0, newPath: path, title: path ?? "Untracked file"))
            files[0].hunks.append(.init(header: "New file"))
            newLine = 1
            newRemaining = lines.count
        }
        for line in lines {
            if line.hasPrefix("diff --git ") {
                let header = String(line.dropFirst(11))
                let paths = Self.headerPaths(header)
                files.append(.init(id: files.count, oldPath: paths?.0, newPath: paths?.1, title: header))
                oldRemaining = 0
                newRemaining = 0
                continue
            }
            if files.isEmpty { files.append(.init(id: 0, title: path ?? "Diff")) }
            let file = files.count - 1
            if let ranges = Self.hunkRanges(line) {
                oldLine = ranges.old.start
                newLine = ranges.new.start
                oldRemaining = ranges.old.count
                newRemaining = ranges.new.count
                files[file].hunks.append(.init(header: line))
            } else if let hunk = files[file].hunks.indices.last,
                      oldRemaining > 0 || newRemaining > 0 || line.hasPrefix("\\ ") {
                let row: Line
                switch line.first {
                case "+" where newRemaining > 0:
                    row = .init(kind: .addition, old: nil, new: newLine, text: String(line.dropFirst()))
                    newLine += 1
                    newRemaining -= 1
                    files[file].additions += 1
                case "-" where oldRemaining > 0:
                    row = .init(kind: .deletion, old: oldLine, new: nil, text: String(line.dropFirst()))
                    oldLine += 1
                    oldRemaining -= 1
                    files[file].deletions += 1
                case " " where oldRemaining > 0 && newRemaining > 0:
                    row = .init(kind: .context, old: oldLine, new: newLine, text: String(line.dropFirst()))
                    oldLine += 1
                    newLine += 1
                    oldRemaining -= 1
                    newRemaining -= 1
                default:
                    row = .init(kind: .note, old: nil, new: nil, text: line)
                }
                files[file].hunks[hunk].lines.append(row)
            } else if line.hasPrefix("--- ") {
                files[file].oldPath = Self.decodePath(String(line.dropFirst(4)), prefix: "a/")
            } else if line.hasPrefix("+++ ") {
                files[file].newPath = Self.decodePath(String(line.dropFirst(4)), prefix: "b/")
            } else if line.hasPrefix("rename from ") {
                files[file].oldPath = Self.decodePath(String(line.dropFirst(12)), prefix: "")
            } else if line.hasPrefix("rename to ") {
                files[file].newPath = Self.decodePath(String(line.dropFirst(10)), prefix: "")
            } else if !line.hasPrefix("index ") && !line.isEmpty {
                files[file].notes.append(line)
            }
        }
    }

    private static func hunkRanges(_ line: String) -> (old: (start: Int, count: Int), new: (start: Int, count: Int))? {
        let fields = line.split(separator: " ", maxSplits: 4)
        guard fields.count >= 4, fields[0] == "@@", fields[3] == "@@" else { return nil }
        func range(_ field: Substring, sign: Character) -> (Int, Int)? {
            guard field.first == sign else { return nil }
            let parts = field.dropFirst().split(separator: ",")
            guard let first = parts.first, let start = Int(first),
                  let count = parts.count == 1 ? 1 : Int(parts[1]) else { return nil }
            return (start, count)
        }
        guard let old = range(fields[1], sign: "-"), let new = range(fields[2], sign: "+") else { return nil }
        return (old, new)
    }

    private static func headerPaths(_ header: String) -> (String, String)? {
        var candidates: [(String, String)] = []
        for index in header.indices where header[index] == " " {
            let left = String(header[..<index])
            let right = String(header[header.index(after: index)...])
            guard left.hasPrefix("a/") || (left.hasPrefix("\"a/") && left.hasSuffix("\"")),
                  right.hasPrefix("b/") || (right.hasPrefix("\"b/") && right.hasSuffix("\"")),
                  let old = decodePath(left, prefix: "a/"),
                  let new = decodePath(right, prefix: "b/") else { continue }
            if old == new { return (old, new) }
            candidates.append((old, new))
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    static func decodePath(_ field: String, prefix: String) -> String? {
        let value = field.hasSuffix("\t") ? String(field.dropLast()) : field
        guard value != "/dev/null" else { return nil }
        var bytes = Array(value.utf8)
        if bytes.first == 34, bytes.last == 34 {
            let quoted = Array(bytes.dropFirst().dropLast())
            bytes = []
            var index = 0
            while index < quoted.count {
                let byte = quoted[index]
                index += 1
                guard byte == 92, index < quoted.count else { bytes.append(byte); continue }
                let escape = quoted[index]
                index += 1
                if (48...55).contains(escape), index + 1 < quoted.count,
                   let octal = UInt8(String(decoding: [escape, quoted[index], quoted[index + 1]], as: UTF8.self), radix: 8) {
                    bytes.append(octal)
                    index += 2
                } else {
                    let escapes: [UInt8: UInt8] = [97: 7, 98: 8, 116: 9, 110: 10, 118: 11, 102: 12, 114: 13]
                    bytes.append(escapes[escape] ?? escape)
                }
            }
        }
        let decoded = String(decoding: bytes, as: UTF8.self)
        return decoded.hasPrefix(prefix) ? String(decoded.dropFirst(prefix.count)) : decoded
    }

    static func changedSpan(_ text: String, comparedTo other: String) -> Range<Int>? {
        guard text != other, text.utf16.count < 4096, other.utf16.count < 4096 else { return nil }
        let a = Array(text)
        let b = Array(other)
        let prefix = zip(a, b).prefix { $0 == $1 }.count
        let suffix = zip(a.dropFirst(prefix).reversed(), b.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let start = String(a.prefix(prefix)).utf16.count
        let end = text.utf16.count - String(a.suffix(suffix)).utf16.count
        return start < end ? start..<end : nil
    }
}
