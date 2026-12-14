import Foundation

/// Pseudocode laid over the code in the code's own place: nothing folds or moves. `runs` are the line ranges that carry
/// pseudocode (blurred unless the reader turned one sharp); `marks` are the texts drawn at a line and column over them.
public struct PseudoLayout: Equatable, Sendable {
    public enum Style: Sendable, Equatable { case section, head, outline, step, note }

    public struct Mark: Equatable, Sendable {
        public let line: Int
        public let col: Int
        public let text: String
        public let style: Style
        /// The tree id (`s0.i1.t2`: section, item, step) of the step or item the mark stands for.
        public let id: String?
        /// How many rows the text may wrap onto when it is wider than the editor: the lines of the run it stands over.
        public let rows: Int

        public init(line: Int, col: Int, text: String, style: Style, id: String?, rows: Int = 1) {
            self.line = line
            self.col = col
            self.text = text
            self.style = style
            self.id = id
            self.rows = rows
        }
    }

    public struct Run: Equatable, Sendable {
        /// 0-based lines.
        public let lines: ClosedRange<Int>
        public let blurred: Bool
    }

    public var runs: [Run] = []
    public var marks: [Mark] = []
    public init() {}

    /// The lines to blur.
    public var bands: [ClosedRange<Int>] { runs.filter(\.blurred).map(\.lines) }

    /// The run that holds `line` (0-based), sharp or blurred: what za and the gutter eye act on.
    public func run(at line: Int) -> Run? { runs.first { $0.lines.contains(line) } }

    static func columns(_ l: String) -> Int { l.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }
    public static func indent(_ l: String) -> Int { columns(String(l.prefix { $0 == " " || $0 == "\t" })) }
    public static func blank(_ l: String) -> Bool { l.allSatisfy(\.isWhitespace) }
    static func closer(_ l: String) -> Bool {
        let t = l.trimmingCharacters(in: .whitespaces)
        return !t.isEmpty && t.allSatisfy { "})];,".contains($0) }
    }
    public static func decoration(_ l: String) -> Bool {
        let t = l.trimmingCharacters(in: .whitespaces)
        return ["///", "//", "#[", "@", "/*", "*"].contains { t.hasPrefix($0) }
    }

    /// What each zoom blurs, with the pseudocode over it:
    /// - File: each section whole, its title on the section's first line, each item's head and outline on its own line.
    /// - Sections: signatures sharp, each body blurred under the item's outline.
    /// - Steps: signatures sharp with the outline on the blank line above the item (none when the line above is code), each
    ///   step blurred under its one line; an item with fewer than two steps stays code.
    /// - Code: no Claude runs.
    /// Items still waiting for Claude (no head) and untitled sections draw nothing. A section's title goes on the blank line
    /// above it (File aside; at Steps one blank line higher when the first item's outline has that line, else none). `firm` runs (pieces, hidden wishlang runs) are always
    /// drawn, with their summary as a step, and Claude's runs that touch one give way. `sharp` holds the first lines of runs
    /// the reader turned sharp: their pseudocode goes with the blur. `edited` replaces step texts by id while a rewrite is
    /// pending, and `status` replaces an item's outline by id (a note such as "Claude is rewriting…").
    public static func build(
        lines: [String], tree: PseudoTree?, zoom: Zoom, sharp: Set<Int> = [], edited: [String: String] = [:],
        status: [String: String] = [:], firm: [Veil] = []
    ) -> PseudoLayout {
        var out = PseudoLayout()
        let n = lines.count
        let taken = firm.map(\.lines)
        func free(_ r: ClosedRange<Int>) -> Bool { !taken.contains { $0.overlaps(r) } }
        func firstText(_ r: ClosedRange<Int>) -> Int { r.first { !blank(lines[$0]) } ?? r.lowerBound }
        /// A run and, while it is blurred, the marks that belong inside it.
        func run(_ r: ClosedRange<Int>, _ marks: [Mark]) {
            let blurred = !sharp.contains(r.lowerBound)
            out.runs.append(Run(lines: r, blurred: blurred))
            if blurred { out.marks += marks }
        }
        /// A mark outside any run, unless a firm run covers its line.
        func plain(_ m: Mark) { if free(m.line...m.line) { out.marks.append(m) } }

        for v in firm where v.from <= v.to && v.to < n {
            let first = firstText(v.lines)
            run(v.lines, [Mark(line: v.from, col: indent(lines[first]), text: v.summary, style: .step, id: nil, rows: v.lines.count)])
        }
        guard zoom != .code, let tree else { return out }

        var sigOf: [String: Int] = [:]
        func sig(_ it: PseudoNode) -> Int {
            let s = max(0, it.start - 1), e = min(n, it.end) - 1
            guard s <= e else { return s }
            return (s...e).first { !blank(lines[$0]) && !decoration(lines[$0]) } ?? s
        }
        /// The blank line directly above an item (its doc comments and attributes are part of it); nil when there is none.
        func above(_ it: PseudoNode) -> Int? {
            let l = it.start - 2
            return l >= 0 && l < n && blank(lines[l]) ? l : nil
        }
        /// The item's outline, or the status that stands in for it.
        func outline(_ iid: String, line: Int, col: Int, text: String, comment: Bool, rows: Int = 1) -> Mark {
            if let note = status[iid] { return Mark(line: line, col: col, text: "// " + note, style: .note, id: iid, rows: rows) }
            return Mark(line: line, col: col, text: (comment ? "// " : "") + text, style: .outline, id: iid, rows: rows)
        }

        for (si, s) in tree.nodes.enumerated() {
            let s0 = max(0, s.start - 1), s1 = min(n, s.end) - 1
            guard s0 <= s1 else { continue }
            let title = "── " + s.summary + " ──"
            let items = s.children.enumerated().filter { PseudoUnits.answered($0.element) }
            if zoom == .file {
                guard !s.summary.isEmpty, free(s0...s1) else { continue }
                var used: Set<Int> = [s0]
                var marks = [Mark(line: s0, col: 0, text: title, style: .section, id: "s\(si)")]
                for (ii, it) in items {
                    var l = sig(it)
                    sigOf["s\(si).i\(ii)"] = l
                    while used.contains(l), l < min(n, it.end) - 1 { l += 1 }
                    guard !used.contains(l) else { continue }
                    used.insert(l)
                    marks.append(Mark(line: l, col: indent(lines[l]) + 2, text: (it.head ?? "") + "  " + it.summary, style: .head, id: nil))
                }
                run(s0...s1, marks)
                continue
            }
            // At Steps the first item's outline takes the blank line above the section; the title then goes one blank line up.
            var titleLine = s0 > 0 && blank(lines[s0 - 1]) ? s0 - 1 : nil
            if zoom == .steps, let t = titleLine, items.contains(where: { above($0.element) == t }) { titleLine = t > 0 && blank(lines[t - 1]) ? t - 1 : nil }
            if !s.summary.isEmpty, let t = titleLine { plain(Mark(line: t, col: 0, text: title, style: .section, id: "s\(si)")) }
            for (ii, it) in items {
                let iid = "s\(si).i\(ii)"
                let g = sig(it)
                sigOf[iid] = g
                var last = min(n, it.end) - 1
                while last > g, closer(lines[last]) || blank(lines[last]) { last -= 1 }
                guard last > g else { continue }
                let overSig = { if let l = above(it) { plain(outline(iid, line: l, col: indent(lines[g]), text: it.summary, comment: false)) } }
                if zoom == .sections {
                    let r = (g + 1)...last
                    guard free(r) else { continue }
                    run(r, [outline(iid, line: g + 1, col: indent(lines[firstText(r)]), text: it.summary, comment: false, rows: r.count)])
                } else if it.children.count < 2 {
                    overSig()
                } else {
                    overSig()
                    for (ti, st) in it.children.enumerated() {
                        let a = max(g + 1, st.start - 1), b = min(last, st.end - 1)
                        guard a <= b, free(a...b) else { continue }
                        let d = st.depth ?? 0
                        let tid = "\(iid).t\(ti)"
                        let text = (d > 0 ? "└ " : "") + (edited[tid] ?? st.summary)
                        run(a...b, [Mark(line: a, col: indent(lines[firstText(a...b)]) + 4 * d, text: text, style: .step, id: tid, rows: b - a + 1)])
                    }
                }
            }
        }
        // A status whose item shows no outline (a sharp run, File zoom) still shows, after the signature.
        for (iid, note) in status where !out.marks.contains(where: { $0.id == iid && $0.style == .note }) {
            if let g = sigOf[iid], g < n { plain(Mark(line: g, col: columns(lines[g]) + 3, text: "// " + note, style: .note, id: iid)) }
        }
        return out
    }
}

/// How pseudocode is coloured: like code.
public enum PseudoInk {
    public enum Kind: Sendable { case keyword, code, string, number, quiet }
    public struct Span: Equatable, Sendable {
        public let range: NSRange
        public let kind: Kind
    }

    private static let keyword = try! NSRegularExpression(pattern: #"\b(if|else|otherwise|for each|for|each|while|until|return|returns|no|none|not|or|and|when|unless|error|errors|fail|fails|bail|then|try|retry|skip|break|stop)\b"#)
    private static let code = try! NSRegularExpression(pattern: #"`[^`]+`|\b\w+\(\)|\b[A-Za-z_][A-Za-z0-9]*(?:(?:_|::|\.)[A-Za-z0-9_]+)+\b|\b[a-z]+[A-Z][A-Za-z0-9]*\b|\b[A-Z][a-z0-9]+[A-Z][A-Za-z0-9]*\b|\b[A-Z][A-Z0-9_]{2,}\b"#)
    private static let string = try! NSRegularExpression(pattern: #""[^"]*"|'[^']*'"#)
    private static let number = try! NSRegularExpression(pattern: #"\b\d+\b"#)
    private static let quiet = try! NSRegularExpression(pattern: #"→|←|;|\||└|<=|>=|==|!=|<|>|\+|=|:"#)

    /// Control words as keywords, code names (snake_case, CamelCase, `a::b`, CONSTANTS, `name()`) as code, strings and
    /// numbers as theirs, arrows and separators quiet; the prose in between has no span. Spans are in paint order: where
    /// two overlap the later one wins.
    public static func spans(_ text: String) -> [Span] {
        let all = NSRange(text.startIndex..., in: text)
        return [(code, Kind.code), (keyword, .keyword), (number, .number), (quiet, .quiet), (string, .string)].flatMap { re, kind in
            re.matches(in: text, range: all).map { Span(range: $0.range, kind: kind) }
        }
    }
}
