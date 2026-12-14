import Foundation

/// A run of code the editor blurs under a one-line card. Lines are 0-based and inclusive; `from...to` is what is
/// blurred, `sig` is the line the block belongs to (the eye and the cursor rule key on it).
public struct Veil: Equatable, Sendable {
    /// Where a veil comes from. `.piece` is your own selection (see `Pieces`); `.generated` and `.prototype` are the runs a
    /// wishlang view hides (see `WishFile.veils`). Anything but `.claude` goes to `Veils.merge` as `firm` and wins over
    /// Claude's blocks.
    public enum Kind: Hashable, Sendable { case claude, piece, generated, prototype }

    public var kind: Kind
    public var sig: Int
    public var from: Int
    public var to: Int
    /// The card's text. Nil when the author's own doc comment above the signature already says it.
    public var summary: String?
    /// "rename?" or "comment stale?" when Claude's reading shares no word with the name or the doc comment.
    public var hint: String?

    public init(kind: Kind = .claude, sig: Int, from: Int, to: Int, summary: String?, hint: String? = nil) {
        self.kind = kind
        self.sig = sig
        self.from = from
        self.to = to
        self.summary = summary
        self.hint = hint
    }

    public var lines: ClosedRange<Int> { from...to }
}

public enum Veils {
    /// Claude's blocks with the firm veils (pieces, hidden runs) laid first: a Claude block that touches one gives way.
    public static func merge(firm: [Veil], claude: [Veil]) -> [Veil] {
        firm + claude.filter { c in !firm.contains { $0.from <= c.to && c.sig <= $0.to } }
    }

    /// Your pieces first, then the runs a wishlang view hides that do not touch one.
    public static func firm(pieces: [Veil], wish: [Veil]) -> [Veil] {
        pieces + wish.filter { w in !pieces.contains { $0.from <= w.to && w.from <= $0.to } }
    }

    /// Everything to blur in a file: `firm` first, then what Claude's summary adds. Without a summary only `firm`.
    public static func compute(tree: PseudoTree?, lines: [String], firm: [Veil] = []) -> [Veil] {
        merge(firm: firm, claude: tree.map { claude($0, lines: lines) } ?? [])
    }

    /// Claude's steps (a section's children, or the section when it has none), each blurred below its first code line.
    public static func claude(_ tree: PseudoTree, lines raw: [String]) -> [Veil] {
        tree.nodes.flatMap { $0.children.isEmpty ? [$0] : $0.children }.compactMap { n in
            let s = n.start - 1, e = min(n.end, raw.count) - 1
            guard s >= 0, e > s else { return nil }
            let sig = (s...e).first { l in
                let t = trimmed(raw[l])
                return !(t.isEmpty || ["//", "#[", "@", "/*", "*"].contains { t.hasPrefix($0) })
            } ?? s
            guard sig < e else { return nil }  // a one-line node has no body to blur
            // The block ends with its declaration: a following item at the same indent is not hidden under this summary.
            var to = e
            if let out = ((sig + 1)...e).first(where: { !trimmed(raw[$0]).isEmpty && indent(raw[$0]) <= indent(raw[sig]) }) {
                to = "})]".contains(trimmed(raw[out]).first ?? " ") ? out : out - 1
            }
            while to > sig, trimmed(raw[to]).isEmpty { to -= 1 }
            guard sig < to, !readsWell(raw[(sig + 1)...to]) else { return nil }
            // Prefer the author's words: a doc comment that agrees with Claude stands as the summary, with no card.
            if let doc = docComment(raw, above: sig) {
                return agree(doc, n.summary)
                    ? Veil(sig: sig, from: sig + 1, to: to, summary: nil)
                    : Veil(sig: sig, from: sig + 1, to: to, summary: n.summary, hint: "comment stale?")
            }
            let renamed = declName(raw[sig]).map { !agree($0, n.summary) } ?? false
            return Veil(sig: sig, from: sig + 1, to: to, summary: n.summary, hint: renamed ? "rename?" : nil)
        }
    }

    private static func trimmed(_ l: String) -> String { l.trimmingCharacters(in: .whitespaces) }
    private static func indent(_ l: String) -> Int { l.prefix { $0 == " " || $0 == "\t" }.count }

    private static let callLine = try! NSRegularExpression(pattern: #"^(let (mut )?\w+ = )?(return )?[\w.:&]+\(.*\)[?;.]*$"#)

    /// Short blocks and bodies that are only calls stay sharp: they already read like pseudocode.
    public static func readsWell(_ body: ArraySlice<String>) -> Bool {
        let lines = body.map(trimmed).filter { !$0.isEmpty && !["}", "{", ")", "});", "};", ")?;", "},"].contains($0) }
        return lines.count <= Tuning.Veil.shortBlock
            || lines.allSatisfy { callLine.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }

    /// The first sentence of the `///` or `/** */` comment right above a declaration, past its attributes.
    public static func docComment(_ raw: [String], above sig: Int) -> String? {
        var parts: [String] = []
        var l = sig - 1
        while l >= 0 {
            let t = trimmed(raw[l])
            if t.hasPrefix("#[") || t.hasPrefix("@") { l -= 1; continue }
            guard t.hasPrefix("///") || t.hasPrefix("/**") || (t.hasPrefix("*") && !t.hasPrefix("*/")) else { break }
            let text = t.drop { "/* ".contains($0) }
            if !text.isEmpty { parts.insert(String(text), at: 0) }
            l -= 1
        }
        guard !parts.isEmpty else { return nil }
        let all = parts.joined(separator: " ")
        return all.range(of: ". ").map { String(all[..<$0.lowerBound]) + "." } ?? all
    }

    /// The declared name on a signature line: fn, func, struct, enum, class, impl, trait, protocol.
    public static func declName(_ line: String) -> String? {
        let words = line.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init)
        guard let i = words.firstIndex(where: { ["fn", "func", "struct", "enum", "class", "impl", "trait", "protocol"].contains($0) }),
              i + 1 < words.count else { return nil }
        return words[i + 1]
    }

    // ponytail: word-stem overlap. A real check would ask Claude whether the summary and the name or comment agree.
    /// Whether two phrases share a word stem (first 4 letters), splitting snake_case and camelCase.
    public static func agree(_ a: String, _ b: String) -> Bool {
        func stems(_ s: String) -> Set<String> {
            let spaced = s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            let skip: Set<String> = ["the", "and", "for", "are", "its", "any", "all", "with", "from", "that", "this", "into", "when", "them", "their", "only", "each", "does"]
            return Set(spaced.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 && !skip.contains($0) }.map { String($0.prefix(4)) })
        }
        return !stems(a).isDisjoint(with: stems(b))
    }
}

/// What the reader did to a file's veils. Keyed by the veil's `sig` line, so it is dropped when the lines move.
public struct VeilState: Equatable, Sendable {
    /// Veils the reader turned sharp (the eye, za), and ones blurred though the cursor is inside.
    public private(set) var sharp: Set<Int> = []
    public private(set) var blurred: Set<Int> = []
    /// zR: everything sharp.
    public private(set) var all = false

    public init() {}

    /// The cursor inside a block keeps it sharp, unless the reader blurred it; zR and the eye turn it sharp.
    public func isBlurred(_ v: Veil, caretLine: Int?) -> Bool {
        if sharp.contains(v.sig) { return false }
        if blurred.contains(v.sig) { return true }
        if all { return false }
        if let c = caretLine, c >= v.sig, c <= v.to { return false }
        return true
    }

    /// The gutter eye and za: a blurred block turns sharp and stays so, a sharp one is blurred even with the cursor in it.
    public mutating func toggle(_ v: Veil, caretLine: Int?) {
        if isBlurred(v, caretLine: caretLine) {
            blurred.remove(v.sig)
            sharp.insert(v.sig)
        } else {
            sharp.remove(v.sig)
            blurred.insert(v.sig)
        }
    }

    /// Blurs the block whatever the cursor or zR say: a piece the reader has just made stays blurred.
    public mutating func blur(_ v: Veil) {
        sharp.remove(v.sig)
        blurred.insert(v.sig)
    }

    /// zR: all sharp.
    public mutating func showAll() {
        blurred = []
        all = true
    }

    /// zM: back to the default, blurred except where the cursor is.
    public mutating func reset() { self = VeilState() }
}

/// What the keys and the mouse ask of the veils; the editor performs them at the cursor's line.
public enum VeilCommand: Sendable, Equatable {
    case toggleAtCaret  // za
    case showAll  // zR
    case hideAll  // zM
    case blurAsOne(ClosedRange<Int>)  // zf on a selection of these 0-based lines, the pill, right-click
    case removePiece  // zd: the piece at the caret
}

public extension Array where Element == Veil {
    /// The veil whose block (signature to last blurred line) holds `line`, the tightest when they nest.
    func at(line: Int) -> Veil? {
        filter { $0.sig <= line && line <= $0.to }.min { $0.to - $0.sig < $1.to - $1.sig }
    }
}
