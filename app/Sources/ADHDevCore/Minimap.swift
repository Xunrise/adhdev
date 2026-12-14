import Foundation
import SwiftTreeSitter

/// A top-level item of a source file (function, type, impl, module…), with its doc comment.
public struct CodeItem: Equatable, Sendable {
    public let name: String
    /// 0-based lines, inclusive; the range starts at the item's doc comment and attributes.
    public let start: Int
    public let end: Int
    /// The first paragraph of the doc comment, on one line; empty when there is none.
    public let doc: String
    /// 0 for a top-level item, 1 for a method inside an impl, trait, module or class.
    public let depth: Int

    public init(name: String, start: Int, end: Int, doc: String = "", depth: Int = 0) {
        self.name = name
        self.start = start
        self.end = end
        self.doc = doc
        self.depth = depth
    }

    public var length: Int { end - start + 1 }
}

extension Syntax {
    private static let itemTypes: Set<String> = [
        "function_item", "struct_item", "enum_item", "union_item", "impl_item", "trait_item", "mod_item", "const_item", "static_item",
        "type_item", "macro_definition", "class_declaration", "interface_declaration", "enum_declaration", "record_declaration",
        "annotation_type_declaration", "method_declaration", "constructor_declaration",
    ]

    /// The top-level items of a Rust or Java file, from the syntax tree. Empty for other languages or unparsable text.
    /// With `nested`, the functions inside impls, traits, modules and classes follow their container, one level down.
    public static func items(_ text: String, path: String, nested: Bool = false) -> [CodeItem] {
        memo.value("items\(nested)|" + path, text) { parseItems(text, path: path, nested: nested) }
    }

    /// `items` when this text of `path` was asked about already; nil when answering would mean parsing it.
    public static func cachedItems(_ text: String, path: String) -> [CodeItem]? { memo.cached("itemsfalse|" + path, text) }

    private static func parseItems(_ text: String, path: String, nested: Bool) -> [CodeItem] {
        guard let config = config(for: path), let root = parse(text, config)?.rootNode else { return [] }
        let ns = text as NSString
        func endRow(_ n: Node) -> Int {
            let r = n.pointRange
            return Int(r.upperBound.column == 0 && r.upperBound.row > r.lowerBound.row ? r.upperBound.row - 1 : r.upperBound.row)
        }
        func startRow(_ n: Node) -> Int { Int(n.pointRange.lowerBound.row) }
        func slice(_ n: Node) -> String { n.range.upperBound <= ns.length ? ns.substring(with: n.range) : "" }
        func name(_ n: Node) -> String {
            if n.nodeType == "impl_item", let t = n.child(byFieldName: "type") { return "impl " + slice(t) }
            return n.child(byFieldName: "name").map(slice) ?? n.nodeType.map { $0.replacingOccurrences(of: "_item", with: "") } ?? "item"
        }
        let containers: Set<String> = ["impl_item", "trait_item", "mod_item", "class_declaration", "interface_declaration", "enum_declaration", "record_declaration"]
        var out: [CodeItem] = []
        func collect(_ parent: Node, depth: Int) {
            let kids = (0..<parent.childCount).compactMap { parent.child(at: $0) }.filter(\.isNamed)
            for (i, k) in kids.enumerated() where k.nodeType.map(itemTypes.contains) == true {
                var start = startRow(k)
                var docs: [String] = []
                var j = i - 1
                // Comments and attributes touching the item belong to it.
                while j >= 0, let t = kids[j].nodeType, ["line_comment", "block_comment", "attribute_item", "marker_annotation", "annotation"].contains(t), endRow(kids[j]) + 1 >= start {
                    if t.hasSuffix("comment") { docs.insert(slice(kids[j]), at: 0) }
                    start = startRow(kids[j])
                    j -= 1
                }
                out.append(CodeItem(name: name(k), start: start, end: endRow(k), doc: docLine(docs), depth: depth))
                if nested, depth == 0, let t = k.nodeType, containers.contains(t) {
                    // the body is `declaration_list` (Rust) or `class_body` (Java): one more level of children
                    for b in (0..<k.childCount).compactMap({ k.child(at: $0) }) where b.nodeType == "declaration_list" || b.nodeType?.hasSuffix("_body") == true {
                        collect(b, depth: 1)
                    }
                }
            }
        }
        collect(root, depth: 0)
        return out
    }

    /// `///` and `/** */` comments, stripped of their markers, up to the first blank line, on one line.
    static func docLine(_ comments: [String]) -> String {
        var lines: [String] = []
        // The grammar may hand several `///` lines over as one comment.
        for c in comments.flatMap({ $0.hasPrefix("/*") ? [$0] : $0.components(separatedBy: "\n") }) {
            if c.hasPrefix("///") && !c.hasPrefix("////") { lines.append(String(c.dropFirst(3))) }
            else if c.hasPrefix("/**") && !c.hasPrefix("/***") {
                var body = String(c.dropFirst(3))
                if body.hasSuffix("*/") { body = String(body.dropLast(2)) }
                lines += body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces).drop { $0 == "*" }.description }
            }
        }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let first = trimmed.drop { $0.isEmpty }
        return first.prefix { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The minimap scrollbar: one card per top-level item, scaled to the file, its edge saying how it changed.
public enum Minimap {
    public enum Edge: Sendable, Equatable { case unchanged, modified, added }

    public struct Card: Equatable, Sendable {
        public let item: CodeItem
        public let edge: Edge
    }

    /// How a range of lines changed: added when every one is new, modified when any line changed or lost text.
    public static func edge(of lines: ClosedRange<Int>, changes: LineChanges?) -> Edge {
        guard let changes else { return .unchanged }
        return lines.allSatisfy(changes.added.contains) ? .added
            : lines.contains { changes.kind(of: $0) != nil || changes.deleted.contains($0) } ? .modified : .unchanged
    }

    public static func cards(_ items: [CodeItem], changes: LineChanges?) -> [Card] {
        items.map { Card(item: $0, edge: edge(of: $0.start...max($0.start, $0.end), changes: changes)) }
    }

    /// The items as the minimap lays them out: no gaps. Each runs to the next one's start, the last to the end of the file,
    /// and what comes before the first item (the imports) is a card of its own.
    public static func tiles(_ items: [CodeItem], lineCount: Int, lead: String = "use …") -> [CodeItem] {
        var starts = items.map { ($0.name, $0.start, $0.doc) }
        if let first = starts.first, first.1 > 0 { starts.insert((lead, 0, "Imports"), at: 0) }
        return starts.enumerated().map { i, t in
            let end = (i + 1 < starts.count ? starts[i + 1].1 : lineCount) - 1
            return CodeItem(name: t.0, start: t.1, end: max(end, t.1), doc: t.2)
        }
    }

    /// Sorted line numbers as runs of consecutive lines, so a tick is one rectangle however many lines changed.
    public static func runs(_ lines: [Int]) -> [(start: Int, count: Int)] {
        var out: [(start: Int, count: Int)] = []
        for l in lines {
            if let last = out.last, last.start + last.count == l { out[out.count - 1].count += 1 } else { out.append((l, 1)) }
        }
        return out
    }

    /// Vertical position and height of a range of lines on a minimap `height` tall for a file of `lineCount` lines shown at
    /// `lineHeight`. A file shorter than the minimap is not stretched.
    public static func frame(start: Int, length: Int, lineCount: Int, lineHeight: Double, height: Double) -> (y: Double, height: Double) {
        let scale = height / max(Double(lineCount) * lineHeight, height)
        return (Double(start) * lineHeight * scale, Double(length) * lineHeight * scale)
    }

    /// The scroll offset that centres the file position under a click at `y`, kept inside the file.
    public static func scrollOffset(clickY y: Double, lineCount: Int, lineHeight: Double, height: Double, viewport: Double) -> Double {
        let content = Double(lineCount) * lineHeight
        let scale = height / max(content, height)
        return min(max(0, y / scale - viewport / 2), max(0, content - viewport))
    }
}
