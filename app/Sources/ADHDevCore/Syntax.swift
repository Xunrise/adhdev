import Foundation
import SwiftTreeSitter
import TreeSitterJava
import TreeSitterRust

/// tree-sitter for the languages we bundle (Rust, Java): highlighting and snapping pseudo ranges to syntax nodes.
public enum Syntax {
    public enum TokenKind: String, Sendable, CaseIterable {
        case keyword, function, type, string, number, comment, macro, attribute, lifetime
    }

    public struct Highlight: Sendable, Equatable {
        /// UTF-16 range in the text.
        public let range: NSRange
        public let kind: TokenKind
    }

    // Built once; only read afterwards.
    nonisolated(unsafe) private static let rust = load(tree_sitter_rust(), name: "Rust")
    nonisolated(unsafe) private static let java = load(tree_sitter_java(), name: "Java")

    /// SwiftTreeSitter finds a grammar's query bundle through `Bundle.main`, which is the test helper's under
    /// `swift test`. So look in the app's Resources first, then beside the binary that holds this code.
    private static func load(_ language: OpaquePointer!, name: String) -> LanguageConfiguration? {
        let bundle = "TreeSitter\(name)_TreeSitter\(name).bundle/Contents/Resources/queries"
        var roots = [Bundle.main.resourceURL].compactMap { $0 }
        var info = Dl_info()
        let anchor: @convention(c) () -> Void = {}
        if dladdr(unsafeBitCast(anchor, to: UnsafeRawPointer.self), &info) != 0, let path = info.dli_fname {
            var dir = URL(fileURLWithPath: String(cString: path))
            for _ in 0..<5 { dir.deleteLastPathComponent(); roots.append(dir) }
        }
        for root in roots {
            let url = root.appendingPathComponent(bundle, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path),
               let c = try? LanguageConfiguration(language, name: name, queriesURL: url) { return c }
        }
        return nil
    }

    private static func config(for path: String) -> LanguageConfiguration? {
        switch (path as NSString).pathExtension {
        case "rs": rust
        case "java": java
        default: nil
        }
    }

    /// "Rust" or "Java"; nil for a file tree-sitter doesn't cover here.
    public static func language(for path: String) -> String? { config(for: path)?.name }

    private static func parse(_ text: String, _ config: LanguageConfiguration) -> MutableTree? {
        let parser = Parser()
        guard (try? parser.setLanguage(config.language)) != nil else { return nil }
        return parser.parse(text)
    }

    public static func highlights(_ text: String, path: String) -> [Highlight] {
        guard let config = config(for: path), let query = config.queries[.highlights], let tree = parse(text, config) else { return [] }
        return query.execute(in: tree).resolve(with: .init(string: text)).highlights().compactMap { h in
            kind(of: h.name).map { Highlight(range: h.range, kind: $0) }
        }
    }

    public static func kind(of capture: String) -> TokenKind? {
        switch capture {
        case "keyword", "variable.builtin", "constant.builtin": .keyword
        case "function.macro": .macro
        case _ where capture.hasPrefix("function"): .function
        case _ where capture.hasPrefix("type"), "constructor": .type
        case _ where capture.hasPrefix("string"), "escape": .string
        case _ where capture.hasPrefix("comment"): .comment
        case "number", "constant": .number
        case "attribute": .attribute
        case "label": .lifetime
        default: nil
        }
    }

    /// Widens each range (1-based lines) until it no longer cuts a syntax node in half. A node that starts on the
    /// range's first line and runs past it is a container whose header the range shares: the range stays inside it.
    /// Nil when the language isn't covered or the text doesn't parse.
    public static func snap(_ nodes: [PseudoNode], text: String, path: String) -> [PseudoNode]? {
        guard let config = config(for: path), let root = parse(text, config)?.rootNode else { return nil }
        func endRow(_ n: Node) -> Int {
            let r = n.pointRange
            return Int(r.upperBound.column == 0 && r.upperBound.row > r.lowerBound.row ? r.upperBound.row - 1 : r.upperBound.row)
        }
        // `anchored`: the node starts on the range's first line. Its body then belongs to the range's header even when
        // it begins a line later (Java: an annotation or modifiers share the first line, `class X {` is the next).
        func widen(_ s: inout Int, _ e: inout Int, _ node: Node, anchored: Bool) {
            for i in 0..<node.childCount {
                guard let c = node.child(at: i), c.isNamed else { continue }
                let cs = Int(c.pointRange.lowerBound.row), ce = endRow(c)
                if ce < s || cs > e || (cs >= s && ce <= e) { continue }   // apart from the range, or inside it
                if cs <= s && ce >= e { widen(&s, &e, c, anchored: cs == s); continue }  // contains it: look inside
                if anchored && cs > s && ce > e { widen(&s, &e, c, anchored: false); continue }  // a body that opens inside the range
                if cs > s { e = ce } else { s = cs }                       // straddles one edge: take it whole
            }
        }
        func snapped(_ n: PseudoNode) -> PseudoNode {
            var s = n.start - 1, e = n.end - 1
            widen(&s, &e, root, anchored: false)
            return PseudoNode(start: s + 1, end: e + 1, summary: n.summary, children: n.children.map(snapped))
        }
        return nodes.map(snapped)
    }
}
