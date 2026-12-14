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

    /// Fallback used while Claude hasn't answered, or when its ranges don't fit: indentation blocks.
    /// A line followed by deeper-indented lines opens a block (nested up to three levels); a closing bracket line joins it.
    public static func indentation(_ lines: [String], summary: String) -> PseudoTree {
        func indentOf(_ l: String) -> Int? {
            l.allSatisfy(\.isWhitespace) ? nil : l.prefix(while: { $0 == " " || $0 == "\t" }).count
        }
        func blocks(_ lo: Int, _ hi: Int, depth: Int) -> [PseudoNode] {
            var out: [PseudoNode] = []
            var i = lo
            while i <= hi {
                guard let base = indentOf(lines[i]) else { i += 1; continue }
                var last = i
                var j = i + 1
                while j <= hi, indentOf(lines[j]).map({ $0 > base }) ?? true {
                    if indentOf(lines[j]) != nil { last = j }
                    j += 1
                }
                guard last > i else { i += 1; continue }
                if last + 1 <= hi, indentOf(lines[last + 1]) == base,
                   let first = lines[last + 1].first(where: { !$0.isWhitespace }), "})]".contains(first) { last += 1 }
                let kids = depth < 3 ? blocks(i + 1, last, depth: depth + 1) : []
                let title = lines[i].trimmingCharacters(in: .whitespaces)
                out.append(PseudoNode(start: i + 1, end: last + 1, summary: title, children: kids))
                i = last + 1
            }
            return out
        }
        return PseudoTree(summary: summary, nodes: blocks(0, lines.count - 1, depth: 1))
    }
}

/// A step as `pseudo.rewrite` returns it: lines counted in the rewritten code, 1 being its first line.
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

public extension PseudoTree {
    /// The tree after item `item` of section `section` was rewritten to `lineCount` lines with `steps`: the item's steps are
    /// the new ones, and every range below it moves by the change in line count, so no new summary is needed.
    func splicing(section: Int, item: Int, lineCount: Int, steps: [PseudoStep]) -> PseudoTree {
        guard nodes.indices.contains(section), nodes[section].children.indices.contains(item) else { return self }
        var t = self
        let old = nodes[section].children[item]
        let delta = lineCount - (old.end - old.start + 1)
        func shift(_ n: inout PseudoNode) {
            if n.start > old.end { n.start += delta }
            if n.end >= old.end { n.end += delta }
            for i in n.children.indices { shift(&n.children[i]) }
        }
        for i in t.nodes.indices { shift(&t.nodes[i]) }
        t.nodes[section].children[item].children = steps.map {
            PseudoNode(start: old.start + $0.start - 1, end: old.start + $0.end - 1, summary: $0.text, depth: $0.depth)
        }
        return t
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
