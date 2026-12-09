import Foundation

/// A range of source lines (1-based, inclusive) with a one-line summary and the ranges nested inside it.
public struct PseudoNode: Codable, Sendable, Equatable {
    public var start: Int
    public var end: Int
    public var summary: String
    public var children: [PseudoNode]

    public init(start: Int, end: Int, summary: String, children: [PseudoNode] = []) {
        self.start = start
        self.end = end
        self.summary = summary
        self.children = children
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

/// ⌘1 to ⌘4. A node is open when its depth is below the raw value.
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
