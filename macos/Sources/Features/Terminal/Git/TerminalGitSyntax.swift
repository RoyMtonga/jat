import Foundation
import SwiftTreeSitter
import TreeSitterBash
import TreeSitterJavaScript
import TreeSitterJSON
import TreeSitterSwift
import TreeSitterTypeScript
import TreeSitterTSX

enum TerminalGitSyntax {
    enum Kind { case keyword, string, comment, number, type, function }
    struct Token: Equatable {
        let range: Range<Int>
        let kind: Kind
    }

    static let byteLimit = 256 * 1024

    static func supports(_ path: String) -> Bool {
        ["ts", "tsx", "js", "jsx", "mjs", "cjs", "swift", "json", "sh", "bash"]
            .contains((path as NSString).pathExtension.lowercased())
    }

    static func highlight(_ source: String?, path: String) -> [Int: [Token]] {
        guard let source, source.utf8.count <= byteLimit,
              let config = configurations[(path as NSString).pathExtension.lowercased()] else { return [:] }
        let parser = Parser()
        guard (try? parser.setLanguage(config.language)) != nil,
              let tree = parser.parse(source) else { return [:] }

        var starts = [0]
        for (index, unit) in source.utf16.enumerated() where unit == 10 {
            starts.append(index + 1)
        }
        let endOfSource = source.utf16.count
        var result: [Int: [Token]] = [:]
        func lineIndex(at offset: Int) -> Int {
            var lower = 0
            var upper = starts.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if starts[middle] <= offset { lower = middle + 1 } else { upper = middle }
            }
            return max(0, lower - 1)
        }

        for capture in config.queries.flatMap({ $0.execute(in: tree).resolve(with: .init(string: source)).highlights() }) {
            guard let kind = tokenKind(capture.name), capture.range.length > 0,
                  capture.range.location >= 0, NSMaxRange(capture.range) <= endOfSource else { continue }
            let first = lineIndex(at: capture.range.location)
            let last = lineIndex(at: NSMaxRange(capture.range) - 1)
            for line in first...last {
                let start = starts[line]
                let end = line + 1 < starts.count ? starts[line + 1] - 1 : endOfSource
                let lower = max(start, capture.range.location)
                let upper = min(end, NSMaxRange(capture.range))
                if lower < upper {
                    result[line + 1, default: []].append(.init(range: (lower - start)..<(upper - start), kind: kind))
                }
            }
        }
        return result
    }

    private static func tokenKind(_ name: String) -> Kind? {
        switch name.split(separator: ".").first {
        case "keyword", "conditional", "repeat", "operator": return .keyword
        case "string", "character": return .string
        case "comment": return .comment
        case "number", "constant", "boolean": return .number
        case "type", "constructor": return .type
        case "function", "method", "property", "tag": return .function
        default: return nil
        }
    }

    private struct Grammar {
        let language: Language
        let queries: [Query]
    }

    private static let configurations: [String: Grammar] = {
        func queryData(_ name: String, query: String = "highlights") -> Data? {
            let path = Bundle.main.resourceURL?
                .appendingPathComponent("TreeSitter\(name).bundle/Contents/Resources/queries/\(query).scm")
            return path.flatMap { try? Data(contentsOf: $0) }
        }

        let javascript = queryData("JavaScript_TreeSitterJavaScript")
        let jsx = queryData("JavaScript_TreeSitterJavaScript", query: "highlights-jsx")
        let typescript = queryData("TypeScript_TreeSitterTypeScript")
        var configurations: [String: Grammar] = [:]
        func register(_ pointer: OpaquePointer?, extensions: [String], sources: [Data?]) {
            guard let pointer else { return }
            let grammar = Language(pointer)
            let queries = sources.compactMap { data in data.flatMap { try? Query(language: grammar, data: $0) } }
            guard !queries.isEmpty else { return }
            for ext in extensions { configurations[ext] = .init(language: grammar, queries: queries) }
        }

        register(tree_sitter_typescript(), extensions: ["ts"], sources: [javascript, typescript])
        register(tree_sitter_tsx(), extensions: ["tsx"], sources: [javascript, jsx, typescript])
        register(tree_sitter_javascript(), extensions: ["js", "jsx", "mjs", "cjs"], sources: [javascript, jsx])
        register(tree_sitter_swift(), extensions: ["swift"], sources: [queryData("Swift_TreeSitterSwift")])
        register(tree_sitter_json(), extensions: ["json"], sources: [queryData("JSON_TreeSitterJSON")])
        register(tree_sitter_bash(), extensions: ["sh", "bash"], sources: [queryData("Bash_TreeSitterBash")])
        return configurations
    }()
}
