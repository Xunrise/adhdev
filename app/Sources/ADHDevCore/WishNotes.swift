import Foundation

/// The notes in the margin left of the editor: a pinned note per block, and the one being hovered.
public enum WishNotes {
    /// Pins are anchors (the first line of a block); a click on a note or its mark flips one.
    public static func toggled(_ pins: Set<Int>, anchor: Int) -> Set<Int> {
        var p = pins
        if p.contains(anchor) { p.remove(anchor) } else { p.insert(anchor) }
        return p
    }

    public struct Shown: Equatable, Sendable {
        public let anchor: Int
        public let pinned: Bool
    }

    /// Every pinned note, in line order, plus the hovered one when it is not pinned already.
    public static func shown(pinned: Set<Int>, hovered: Int?) -> [Shown] {
        var out = pinned.sorted().map { Shown(anchor: $0, pinned: true) }
        if let hovered, !pinned.contains(hovered) { out.append(Shown(anchor: hovered, pinned: false)) }
        return out.sorted { $0.anchor < $1.anchor }
    }

    /// The top of each note, level with its anchor line. A note that would cover the one above is pushed below it.
    /// `wanted` and `heights` are in order of anchor.
    public static func place(wanted: [Double], heights: [Double], gap: Double) -> [Double] {
        var out: [Double] = []
        var floor = -Double.infinity
        for (y, h) in zip(wanted, heights) {
            let top = max(y, floor)
            out.append(top)
            floor = top + h + gap
        }
        return out
    }
}

/// The hovered note: entering a block shows its note at once, moving along the same block keeps it where it is, and
/// leaving lingers briefly so crossing to the next line never flickers.
public struct NoteHover: Equatable, Sendable {
    public private(set) var anchor: Int?
    private var leftAt: Date?

    public init() {}

    public mutating func enter(anchor: Int) {
        self.anchor = anchor
        leftAt = nil
    }

    public mutating func leave(now: Date) {
        if anchor != nil, leftAt == nil { leftAt = now }
    }

    /// The anchor to show at `now`, dropping it once the linger has passed.
    public mutating func shown(now: Date, linger: TimeInterval) -> Int? {
        if let leftAt, now.timeIntervalSince(leftAt) >= linger { anchor = nil; self.leftAt = nil }
        return anchor
    }
}
