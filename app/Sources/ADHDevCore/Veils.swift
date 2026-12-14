import Foundation

/// A run of lines the reader or a wishlang view asks to have blurred, under a one-line summary. Lines are 0-based and
/// inclusive. These are the "firm" runs of the pseudocode view: they stay whatever Claude's outline says, and win over its runs.
public struct Veil: Equatable, Sendable {
    /// `.piece` is your own selection (see `Pieces`); `.generated` and `.prototype` are the runs a wishlang view hides (see
    /// `WishFile.veils`).
    public enum Kind: Hashable, Sendable { case piece, generated, prototype }

    public var kind: Kind
    public var from: Int
    public var to: Int
    public var summary: String

    public init(kind: Kind, from: Int, to: Int, summary: String) {
        self.kind = kind
        self.from = from
        self.to = to
        self.summary = summary
    }

    public var lines: ClosedRange<Int> { from...to }
}

public enum Veils {
    /// Your pieces first, then the runs a wishlang view hides that do not touch one.
    public static func firm(pieces: [Veil], wish: [Veil]) -> [Veil] {
        pieces + wish.filter { w in !pieces.contains { $0.from <= w.to && w.from <= $0.to } }
    }
}

/// What the reader did to a file's runs: the ones they turned sharp (za, the gutter eye), by the run's first line. Run
/// starts differ per zoom and move with edits, so the set is dropped when the zoom or the outline changes.
public struct VeilState: Equatable, Sendable {
    public private(set) var sharp: Set<Int> = []

    public init() {}

    public func isBlurred(start: Int) -> Bool { !sharp.contains(start) }

    /// The gutter eye and za: a blurred run turns sharp, a sharp one blurred.
    public mutating func toggle(start: Int) {
        if !sharp.insert(start).inserted { sharp.remove(start) }
    }

    /// A piece the reader has just made stays blurred.
    public mutating func blur(start: Int) { sharp.remove(start) }
}

/// What the keys and the mouse ask of the runs; the editor performs them at the cursor's line.
public enum VeilCommand: Sendable, Equatable {
    case toggleAtCaret  // za
    case blurAsOne(ClosedRange<Int>)  // zf on a selection of these 0-based lines, the pill, right-click
    case removePiece  // zd: the piece at the caret
}
