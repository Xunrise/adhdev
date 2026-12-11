import Foundation

/// ␣w picks what the editor shows of a wishlang file. Each view has its own key after ␣w; the key of the active view
/// returns to all code.
public enum WishView: Equatable, Sendable {
    case all, hideGenerated, hidePrototype, yoursOnly

    /// a all code, g hide generated, p hide prototype, y yours only.
    public static func forKey(_ c: Character) -> WishView? {
        switch c {
        case "a": .all
        case "g": .hideGenerated
        case "p": .hidePrototype
        case "y": .yoursOnly
        default: nil
        }
    }

    /// The view after its key is pressed while this one is active.
    public func pressed(_ key: Character) -> WishView {
        guard let next = Self.forKey(key) else { return self }
        return next == self ? .all : next
    }

    public var label: String {
        switch self {
        case .all: "all code"
        case .hideGenerated: "generated hidden"
        case .hidePrototype: "prototype hidden"
        case .yoursOnly: "yours only"
        }
    }

    fileprivate func hides(_ mark: WishMark) -> Bool {
        switch (self, mark) {
        case (.hideGenerated, .generated), (.hideGenerated, .fresh), (.yoursOnly, .generated), (.yoursOnly, .fresh): true
        case (.hidePrototype, .prototype), (.yoursOnly, .prototype): true
        default: false
        }
    }
}

/// A run of lines a view hides, shown as one card with the block's reason.
public struct WishRun: Equatable, Sendable {
    public let from: Int
    public let to: Int
    public let prototype: Bool
    public let reason: String

    public var count: Int { to - from + 1 }
    public var label: String { "\(prototype ? "prototype" : "generated") · \(count) lines" + (reason.isEmpty ? "" : " · \(reason)") }
}

extension WishFile {
    /// The runs of lines `view` hides. A blank line between two hidden lines joins the run.
    public func runs(_ view: WishView) -> [WishRun] {
        guard view != .all else { return [] }
        let hidden = { (l: Int) in l >= 0 && l < lines.count && view.hides(mark(l)) }
        let blank = { (l: Int) in lines[l].trimmingCharacters(in: .whitespaces).isEmpty }
        var out: [WishRun] = []
        var l = 0
        while l < lines.count {
            guard hidden(l) else { l += 1; continue }
            var e = l
            while e + 1 < lines.count, hidden(e + 1) || (blank(e + 1) && hidden(e + 2)) { e += 1 }
            let hover = state.block(at: l).map { WishHover($0.hover) }
            out.append(WishRun(from: l, to: e, prototype: state.prototype.contains(l), reason: hover.map { $0.reason.isEmpty ? $0.head : $0.reason } ?? ""))
            l = e + 1
        }
        return out
    }

    /// Where `{` and `}` stop. Under a view: every item the view leaves visible (methods included) and the first line
    /// after each card. Without one: the top-level items, as before.
    public func stops(items: [CodeItem], view: WishView) -> [Int] {
        guard view != .all else { return items.filter { $0.depth == 0 }.map(\.start) }
        let runs = runs(view)
        let visible = items.map(\.start).filter { s in !runs.contains { $0.from <= s && s <= $0.to } }
        return Array(Set(visible + runs.map { $0.to + 1 }.filter { $0 < lines.count })).sorted()
    }
}

public enum Stops {
    /// The stop after `line` (or before it), nil when there is none that way.
    public static func next(from line: Int, in stops: [Int], forward: Bool) -> Int? {
        forward ? stops.first { $0 > line } : stops.last { $0 < line }
    }
}
