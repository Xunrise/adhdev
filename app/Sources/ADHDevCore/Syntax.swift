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

    static func config(for path: String, override: String? = nil) -> LanguageConfiguration? {
        // The registry decides (the user's per-file override included), not the bare extension.
        switch Languages.detect(path, override: override)?.syntax {
        case "rust": rust
        case "java": java
        default: nil
        }
    }

    /// "Rust" or "Java"; nil for a file tree-sitter doesn't cover here.
    public static func language(for path: String, override: String? = nil) -> String? { config(for: path, override: override)?.name }

    static func parse(_ text: String, _ config: LanguageConfiguration) -> MutableTree? {
        let parser = Parser()
        guard (try? parser.setLanguage(config.language)) != nil else { return nil }
        return parser.parse(text)
    }

    static let memo = ContentMemo()

    /// `override` is the user's language choice for the file (`LanguageSettings.override`); nil goes by the name.
    public static func highlights(_ text: String, path: String, override: String? = nil) -> [Highlight] {
        memo.value("highlights|" + (override ?? "") + "|" + path, text) {
            guard let config = config(for: path, override: override), let query = config.queries[.highlights], let tree = parse(text, config) else { return [] }
            return query.execute(in: tree).resolve(with: .init(string: text)).highlights().compactMap { h in
                kind(of: h.name).map { Highlight(range: h.range, kind: $0) }
            }
        }
    }

    /// `highlights` when this text of `path` was asked about already; nil when answering would mean parsing it.
    public static func cachedHighlights(_ text: String, path: String, override: String? = nil) -> [Highlight]? {
        memo.cached("highlights|" + (override ?? "") + "|" + path, text)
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

    public struct Symbol: Sendable, Equatable {
        public enum Kind: String, Sendable { case function, type, enumeration, trait, impl, module, constant, macro }
        public let name: String
        public let kind: Kind
        /// First line (0-based) of the item itself, below its attributes and doc comments for Rust.
        public let line: Int
        /// 0 for a top-level item, 1 for a member of an impl, trait or class.
        public let depth: Int
        public init(name: String, kind: Kind, line: Int, depth: Int) { self.name = name; self.kind = kind; self.line = line; self.depth = depth }
    }

    private static let symbolKinds: [String: Symbol.Kind] = [
        "function_item": .function, "function_signature_item": .function, "struct_item": .type, "union_item": .type,
        "enum_item": .enumeration, "trait_item": .trait, "impl_item": .impl, "mod_item": .module, "const_item": .constant,
        "static_item": .constant, "type_item": .type, "macro_definition": .macro,
        "class_declaration": .type, "record_declaration": .type, "interface_declaration": .trait, "enum_declaration": .enumeration,
        "annotation_type_declaration": .trait, "method_declaration": .function, "constructor_declaration": .function,
    ]

    /// A file's items in source order: top-level ones, and the members of an impl, trait or class under them.
    /// Empty when the language isn't covered or the text doesn't parse.
    public static func outline(_ text: String, path: String) -> [Symbol] {
        memo.value("outline|" + path, text) { parseOutline(text, path: path) }
    }

    private static func parseOutline(_ text: String, path: String) -> [Symbol] {
        guard let config = config(for: path), let root = parse(text, config)?.rootNode else { return [] }
        let ns = text as NSString
        func name(_ n: Node, _ kind: Symbol.Kind) -> String? {
            if kind == .impl {
                guard let ty = n.child(byFieldName: "type") else { return nil }
                let t = ns.substring(with: ty.range)
                return n.child(byFieldName: "trait").map { ns.substring(with: $0.range) + " for " + t } ?? t
            }
            return n.child(byFieldName: "name").map { ns.substring(with: $0.range) }
        }
        var out: [Symbol] = []
        func walk(_ node: Node, depth: Int) {
            for i in 0..<node.namedChildCount {
                guard let c = node.namedChild(at: i), let type = c.nodeType else { continue }
                guard let kind = symbolKinds[type] else {
                    // Containers that only wrap items: Java's enum body, Rust's declaration list.
                    if depth > 0, type == "enum_body_declarations" { walk(c, depth: depth) }
                    continue
                }
                if let n = name(c, kind) { out.append(Symbol(name: n, kind: kind, line: Int(c.pointRange.lowerBound.row), depth: depth)) }
                if depth == 0, let body = c.child(byFieldName: "body") { walk(body, depth: 1) }
            }
        }
        walk(root, depth: 0)
        return out
    }

    /// The symbol a 0-based line is in: the last one that starts at or above it (a member before its container's next sibling).
    public static func enclosing(line: Int, in symbols: [Symbol]) -> Symbol? {
        symbols.last { $0.line <= line }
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

/// The last answer per question and path: the same text asks once, however many callers ask (the editor, the minimap,
/// the tree, spots) and however often the file is reopened. Safe to use off the main thread.
public final class ContentMemo: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (text: String, value: Any)] = [:]

    public init() {}

    /// The answer stored under `key` for exactly this `text`; nil for another text or none.
    public func cached<T>(_ key: String, _ text: String) -> T? {
        lock.withLock { entries[key].flatMap { $0.text == text ? $0.value as? T : nil } }
    }

    public func store<T>(_ key: String, _ text: String, _ value: T) {
        lock.withLock {
            // ponytail: forgets everything past 256 files; an LRU if a big repo thrashes it
            if entries.count >= 256 && entries[key] == nil { entries.removeAll() }
            entries[key] = (text, value)
        }
    }

    public func value<T>(_ key: String, _ text: String, _ make: () -> T) -> T {
        if let v: T = cached(key, text) { return v }
        let v = make()
        store(key, text, v)
        return v
    }

    /// Forgets the entries whose key starts with `prefix` (a server said its answers are stale).
    public func clear(prefix: String) {
        lock.withLock { entries = entries.filter { !$0.key.hasPrefix(prefix) } }
    }
}
