import Foundation

/// Lines the reader blurred as one. The daemon keeps them (`piece.add`); the editor finds one again by the text of its
/// first line, so it survives edits above it and a restart. Lines are 0-based.
public struct Piece: Equatable, Sendable, Decodable {
    /// Nil until the daemon has stored it, while Claude is still summarising.
    public var id: Int?
    public var start: Int
    public var end: Int
    /// The first line's text, as it was.
    public var first: String
    /// Claude's one line; nil while it is awaited, empty when Claude failed.
    public var summary: String?

    public init(id: Int? = nil, start: Int, end: Int, first: String, summary: String? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.first = first
        self.summary = summary
    }

    /// Where the piece is now: its saved lines when the first line still matches, else the nearest line that does,
    /// keeping its length (cut at the end of the file). Nil when no line matches.
    public func placed(in lines: [String]) -> ClosedRange<Int>? {
        let key = first.trimmingCharacters(in: .whitespaces)
        let matches = { (l: Int) in lines.indices.contains(l) && lines[l].trimmingCharacters(in: .whitespaces) == key }
        guard let s = matches(start) ? start : lines.indices.filter(matches).min(by: { abs($0 - start) < abs($1 - start) }) else { return nil }
        return s...min(s + max(0, end - start), lines.count - 1)
    }

    /// What the card says.
    public var card: String {
        guard let summary else { return "summarising…" }
        return summary.isEmpty ? "no summary: Claude failed" : summary
    }
}

public enum Pieces {
    /// A veil per piece that can still be found, blurred whole (first line too) under its summary.
    public static func veils(_ pieces: [Piece], lines: [String]) -> [Veil] {
        pieces.compactMap { p in
            p.placed(in: lines).map { Veil(kind: .piece, sig: $0.lowerBound, from: $0.lowerBound, to: $0.upperBound, summary: p.card) }
        }
    }

    /// The pieces that cover any of `range`: a new piece replaces them.
    public static func overlapping(_ pieces: [Piece], lines: [String], range: ClosedRange<Int>) -> [Piece] {
        pieces.filter { $0.placed(in: lines)?.overlaps(range) ?? false }
    }

    /// The first line's text of a piece over `range`, for the daemon.
    public static func new(_ range: ClosedRange<Int>, lines: [String]) -> Piece {
        Piece(start: range.lowerBound, end: range.upperBound, first: lines[range.lowerBound])
    }
}
