import Foundation

/// The pseudocode view as display text: summary rows, `⋯ N lines` gap rows and code rows, with the UTF-16 range of each.
public struct Projection: Sendable {
    public enum Kind: Sendable, Equatable {
        case summary(open: Bool)
        case gap(open: Bool)
        case code
    }

    public struct Row: Sendable, Equatable {
        public let kind: Kind
        /// Toggle id of a summary or gap row, stable across zoom changes and other toggles. Nil for code rows.
        public let id: String?
        public let depth: Int
        /// 0-based source line the row starts at.
        public let line: Int
        /// UTF-16 range in `text`, without the newline.
        public let range: NSRange
        /// UTF-16 length of the leading indent and the `▸ ` / `▾ ` mark on summary and gap rows; 0 on code rows.
        public let markLength: Int
    }

    public private(set) var text = ""
    public private(set) var rows: [Row] = []

    /// The root (the whole file) is depth 0. A node is open when its depth is below `zoom`; an id in `toggled` flips that.
    /// Lines inside an open node that no child covers become a closed gap row; a gap of only blanks or brackets is dropped.
    public static func build(lines: [String], tree: PseudoTree, zoom: Zoom, toggled: Set<String>) -> Projection {
        var p = Projection()
        var length = 0
        func emit(_ s: String, _ kind: Kind, id: String?, depth: Int, line: Int, mark: Int) {
            if !p.rows.isEmpty { p.text += "\n"; length += 1 }
            let n = (s as NSString).length
            p.rows.append(Row(kind: kind, id: id, depth: depth, line: line, range: NSRange(location: length, length: n), markLength: mark))
            p.text += s
            length += n
        }
        func isOpen(_ id: String, _ byDefault: Bool) -> Bool { toggled.contains(id) ? !byDefault : byDefault }
        func mark(_ depth: Int, open: Bool) -> String { String(repeating: "  ", count: depth) + (open ? "▾ " : "▸ ") }

        func body(_ start: Int, _ end: Int, _ children: [PseudoNode], depth: Int, id: String) {
            var gapStart: Int?
            func flush(upTo: Int) {
                guard let g = gapStart else { return }
                gapStart = nil
                let run = g..<upTo
                guard run.contains(where: { lines[$0].contains { $0.isLetter || $0.isNumber } }) else { return }
                if children.isEmpty {
                    for l in run { emit(lines[l], .code, id: nil, depth: depth, line: l, mark: 0) }
                    return
                }
                let gapId = "\(id).g\(g)"
                let open = isOpen(gapId, false)
                let m = mark(depth, open: open)
                emit(m + "⋯ \(run.count) lines", .gap(open: open), id: gapId, depth: depth, line: g, mark: (m as NSString).length)
                if open { for l in run { emit(lines[l], .code, id: nil, depth: depth, line: l, mark: 0) } }
            }
            var line = start
            var next = children.startIndex
            while line <= end {
                if next < children.endIndex, children[next].start - 1 == line {
                    flush(upTo: line)
                    summary(children[next], depth: depth, id: "\(id).\(next)")
                    line = children[next].end
                    next += 1
                } else {
                    if gapStart == nil { gapStart = line }
                    line += 1
                }
            }
            flush(upTo: end + 1)
        }
        func summary(_ n: PseudoNode, depth: Int, id: String) {
            let open = isOpen(id, depth < zoom.rawValue)
            let m = mark(depth, open: open)
            emit(m + n.summary, .summary(open: open), id: id, depth: depth, line: n.start - 1, mark: (m as NSString).length)
            if open { body(n.start - 1, min(n.end, lines.count) - 1, n.children, depth: depth + 1, id: id) }
        }
        summary(PseudoNode(start: 1, end: lines.count, summary: tree.summary, children: tree.nodes), depth: 0, id: "r")
        return p
    }

    /// The row a display-text offset falls on.
    public func row(at offset: Int) -> Row? {
        rows.last { $0.range.location <= offset }
    }

    /// The source offset a display offset on a code row stands for; nil on summary and gap rows.
    public func sourceOffset(forDisplay offset: Int, lineStarts: [Int]) -> Int? {
        guard let r = row(at: offset), r.kind == .code, r.line < lineStarts.count else { return nil }
        return lineStarts[r.line] + min(offset - r.range.location, r.range.length)
    }
}
