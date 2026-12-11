import Foundation

/// What a box or card shows in the space it has, at the constant text size: its headline, then as many change rows
/// and evidence lines as fit, the rest as "+ n more". A pure decision from the content and the space left.
public enum RouteDetail {
    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case row, evidence, turn, count }
        public let kind: Kind
        public let text: String
        /// A change row's status ("shipped", "partial"...).
        public var status = ""
        public var tag: ChangeCard.Row.Tag = .none
        public var tone: ChangeCard.Row.Tone = .ok
        /// The mark before an evidence line or a turn.
        public var glyph = ""
        public var height: Double { kind == .row ? RouteDetail.rowHeight : RouteDetail.lineHeight }
    }

    public struct Fit: Equatable, Sendable {
        public let shown: [Line]
        /// How many lines did not fit; one line of room was kept for "+ n more".
        public let more: Int
        public init(shown: [Line], more: Int) { self.shown = shown; self.more = more }
    }

    public static let rowHeight = 20.0
    public static let lineHeight = 16.0
    /// Between the headline and the list, and under the list.
    public static let listGap = 6.0
    static let charWidth = 8.5

    public static func height(of lines: [Line]) -> Double { lines.reduce(0) { $0 + $1.height } }

    /// The lines that fit in `height`; when not all do, the last line of room is kept for "+ n more".
    public static func fit(_ lines: [Line], height: Double) -> Fit {
        if self.height(of: lines) <= height { return Fit(shown: lines, more: 0) }
        var used = lineHeight, shown: [Line] = []
        for l in lines {
            if used + l.height > height { break }
            shown.append(l); used += l.height
        }
        return Fit(shown: shown, more: lines.count - shown.count)
    }

    /// A text wrapped at the constant size: how many lines it takes in `width`, at most `limit`.
    public static func wrapped(_ text: String, width: Double, limit: Int) -> Int {
        max(1, min(limit, Int(ceil(Double(text.count) * charWidth / max(width, 40)))))
    }

    /// A leg's change rows, then what Claude checked.
    public static func lines(leg: RouteGraph.Node, evidence: [RouteGraph.Node]) -> [Line] {
        let rows = (leg.changes ?? []).map { c -> Line in
            let r = ChangeCard.row(c)
            return Line(kind: .row, text: r.text, status: r.status, tag: r.tag, tone: r.tone)
        }
        let checks = evidence.map { Line(kind: .evidence, text: $0.text ?? "", glyph: $0.ev == "ok" ? "✓" : $0.ev == "found" ? "!" : "?") }
        return rows + checks
    }

    /// A phase: what shipped and what was not asked for, then its turns.
    public static func lines(phaseOf legs: [RouteGraph.Node], turns: [String]) -> [Line] {
        let changes = legs.flatMap { $0.changes ?? [] }
        let shipped = changes.filter { ChangeCard.row($0).tone == .ok }.count, unasked = changes.filter(\.unasked).count
        var counts: [String] = []
        if shipped > 0 { counts.append("\(shipped) shipped") }
        if unasked > 0 { counts.append("\(unasked) not asked for") }
        return (counts.isEmpty ? [] : [Line(kind: .count, text: counts.joined(separator: " · "))])
            + turns.map { Line(kind: .turn, text: $0, glyph: "·") }
    }

    /// How a leg card spends its height: the headline's lines, whether the "Not asked for" tag fits, and the rest.
    /// `height` nil is the expanded card: everything, the headline up to three lines.
    public struct CardPlan: Equatable, Sendable {
        public let headlineLines: Int
        public let tag: Bool
        public let fit: Fit
        /// What the card needs to show all it was given.
        public let full: Double
    }

    public static let cardPad = 10.0

    public static func plan(headline: String, unasked: Bool, lines: [Line], width: Double, height: Double?) -> CardPlan {
        let inner = width - 2 * cardPad
        let hl = wrapped(headline, width: inner, limit: height == nil ? 3 : (height! >= 110 ? 2 : 1))
        let tag = unasked && (height ?? 64) >= 64
        let head = Double(hl) * 20 + (tag ? 14 : 0) + 2 * cardPad
        let full = head + (lines.isEmpty ? 0 : listGap + Self.height(of: lines))
        let room = (height ?? full) - head - listGap
        return CardPlan(headlineLines: hl, tag: tag, fit: Self.fit(lines, height: lines.isEmpty ? 0 : room), full: full)
    }
}
