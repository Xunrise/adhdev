import Foundation

/// A range of source lines (1-based, inclusive) with a one-line summary and the ranges nested inside it. The tree is
/// sections, their items (functions, types), and an item's steps.
public struct PseudoNode: Codable, Sendable, Equatable {
    public var start: Int
    public var end: Int
    public var summary: String
    public var children: [PseudoNode]
    /// An item's declaration cut to its name and parameter names (`fn load(conn, key)`); its `summary` is the outline.
    public var head: String?
    /// A step's depth: 1 for an outcome of the step above, else 0.
    public var depth: Int?

    public init(start: Int, end: Int, summary: String, children: [PseudoNode] = [], head: String? = nil, depth: Int? = nil) {
        self.start = start
        self.end = end
        self.summary = summary
        self.children = children
        self.head = head
        self.depth = depth
    }
}

/// The pseudocode of one file: a summary of the whole file and its top-level ranges.
public struct PseudoTree: Codable, Sendable, Equatable {
    public var summary: String
    public var nodes: [PseudoNode]

    public init(summary: String, nodes: [PseudoNode]) {
        self.summary = summary
        self.nodes = nodes
    }
}

/// ⌘1 to ⌘4: what is blurred under pseudocode. File blurs whole sections, Sections whole bodies, Steps each step, Code nothing.
public enum Zoom: Int, CaseIterable, Sendable {
    case file, sections, steps, code
    public var label: String { ["File", "Sections", "Steps", "Code"][rawValue] }
}

public enum PseudoRanges {
    /// Keeps the ranges that lie inside `lo...hi` (and so inside their parent) and don't overlap a sibling.
    /// Siblings are ordered by start; a range that is out of bounds, inverted or overlapping is dropped with its children.
    public static func validate(_ nodes: [PseudoNode], within lo: Int, _ hi: Int) -> [PseudoNode] {
        var out: [PseudoNode] = []
        var after = lo - 1
        for var n in nodes.sorted(by: { $0.start < $1.start }) where n.start >= lo && n.end <= hi && n.start <= n.end && n.start > after {
            n.children = validate(n.children, within: n.start, n.end)
            out.append(n)
            after = n.end
        }
        return out
    }
}

/// A step as `pseudo.summarise` and `pseudo.rewrite` return it: lines counted in the item's code, 1 being its first line.
public struct PseudoStep: Decodable, Sendable, Equatable {
    public let start, end: Int
    public let text: String
    public let depth: Int

    public init(start: Int, end: Int, text: String, depth: Int) {
        self.start = start
        self.end = end
        self.text = text
        self.depth = depth
    }
}

/// A line diff between two versions of a function, for the review panel.
public enum LineDiff {
    public enum Kind: Sendable { case same, added, removed }
    public struct Row: Equatable, Sendable {
        public let kind: Kind
        public let text: String
    }

    /// Lines of `new` with the removed lines of `old` before the added lines that replace them.
    public static func lines(_ old: [String], _ new: [String]) -> [Row] {
        let d = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in d {
            switch c {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var out: [Row] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) { out.append(Row(kind: .removed, text: old[i])); i += 1 }
            else if j < new.count, inserted.contains(j) { out.append(Row(kind: .added, text: new[j])); j += 1 }
            else { if j < new.count { out.append(Row(kind: .same, text: new[j])) }; i += 1; j += 1 }
        }
        return out
    }
}

/// One item of a file that Claude outlines on its own: a function, method or type, with the doc comments and attributes
/// above it. Its text is the cache key, so an unchanged item is never asked about twice.
public struct PseudoUnit: Equatable, Sendable {
    /// 0-based lines, inclusive.
    public let start: Int
    public let end: Int
    public let code: String

    public init(start: Int, end: Int, code: String) {
        self.start = start
        self.end = end
        self.code = code
    }

    public var lines: ClosedRange<Int> { start...end }
}

/// Claude's answer for one item (`pseudo.summarise`): steps count lines of the item's text, 1 being its first line.
public struct ItemPseudo: Decodable, Sendable, Equatable {
    public let head: String
    public let outline: String
    public let steps: [PseudoStep]

    public init(head: String, outline: String, steps: [PseudoStep]) {
        self.head = head
        self.outline = outline
        self.steps = steps
    }
}

/// Claude's sections for a file (`pseudo.sections`): each starts at the first line (1-based) of its first item.
public struct FileSections: Decodable, Sendable, Equatable {
    public struct Section: Decodable, Sendable, Equatable {
        public let start: Int
        public let title: String
        public init(start: Int, title: String) { self.start = start; self.title = title }
    }
    public let summary: String
    public let sections: [Section]
    public init(summary: String, sections: [Section]) { self.summary = summary; self.sections = sections }
}

public enum PseudoUnits {
    /// The items Claude is asked about (functions and methods, types, everything but a container that has members; none
    /// shorter than `Tuning.Pseudo.minLines`), and the item list the sections are asked from: `N| declaration`, members
    /// indented under their container.
    public static func of(_ text: String, path: String) -> (units: [PseudoUnit], listing: String) {
        let items = Syntax.items(text, path: path, nested: true)
        let lines = text.components(separatedBy: "\n")
        var units: [PseudoUnit] = []
        var listing = ""
        for (i, it) in items.enumerated() where it.start <= it.end && it.end < lines.count {
            let range = it.start...it.end
            let decl = range.first { !PseudoLayout.blank(lines[$0]) && !PseudoLayout.decoration(lines[$0]) } ?? it.start
            listing += "\(it.start + 1)| \(String(repeating: "  ", count: it.depth))\(lines[decl].trimmingCharacters(in: .whitespaces))\n"
            let container = i + 1 < items.count && items[i + 1].depth > it.depth
            guard !container, it.length >= Tuning.Pseudo.minLines else { continue }
            units.append(PseudoUnit(start: it.start, end: it.end, code: lines[range].joined(separator: "\n")))
        }
        return (units, listing)
    }

    /// The order to ask in: the items on screen (0-based lines) first, top to bottom, then the rest nearest first.
    public static func ordered(_ units: [PseudoUnit], visible: ClosedRange<Int>) -> [PseudoUnit] {
        func gap(_ u: PseudoUnit) -> Int {
            u.lines.overlaps(visible) ? 0 : u.start > visible.upperBound ? u.start - visible.upperBound : visible.lowerBound - u.end
        }
        return units.enumerated().sorted { (gap($0.element), $0.offset) < (gap($1.element), $1.offset) }.map(\.element)
    }

    /// The file's tree from what is in: sections (one untitled section for the whole file until Claude's are in), each
    /// holding its items. An item still waiting for Claude is a placeholder (no head, no outline, no steps) so the tree
    /// ids of the others stay put as answers come in.
    public static func tree(_ units: [PseudoUnit], results: [String: ItemPseudo], sections: FileSections?, lineCount: Int) -> PseudoTree {
        let items = units.map { u -> PseudoNode in
            let line = u.start + 1
            guard let r = results[u.code] else { return PseudoNode(start: line, end: u.end + 1, summary: "") }
            let steps = r.steps.map { PseudoNode(start: line + $0.start - 1, end: line + $0.end - 1, summary: $0.text, depth: $0.depth) }
            return PseudoNode(start: line, end: u.end + 1, summary: r.outline, children: steps, head: r.head)
        }
        // A start inside an item would cut it in two: it is dropped. The first section reaches up to the file's top.
        let inside = { (s: Int) in units.contains { $0.start + 1 < s && s <= $0.end + 1 } }
        var titles = Dictionary((sections?.sections ?? []).map { ($0.start, $0.title) }, uniquingKeysWith: { a, _ in a })
        var starts = titles.keys.filter { $0 >= 1 && $0 <= lineCount && !inside($0) }.sorted()
        if let first = starts.first, first != 1 { titles[1] = titles[first]; starts[0] = 1 }
        if starts.isEmpty { starts = [1] }
        let nodes = starts.enumerated().map { i, s in
            let e = i + 1 < starts.count ? starts[i + 1] - 1 : lineCount
            return PseudoNode(start: s, end: e, summary: titles[s] ?? "", children: items.filter { s <= $0.start && $0.end <= e })
        }
        return PseudoTree(summary: sections?.summary ?? "", nodes: nodes.filter { !$0.children.isEmpty })
    }

    /// Whether the item has Claude's answer (a placeholder has no head).
    public static func answered(_ item: PseudoNode) -> Bool { item.head != nil }
}
