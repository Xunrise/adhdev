import Foundation

/// The dashed "New branch" boxes of a route: what each shows, and where they go. A branch hangs off whatever is on
/// screen for its branch point (a card or the box that merged it), on one row under everything else, so it never
/// overlaps a card, a box or a note.
public enum RouteBranches {
    public static let width = 220.0
    static let listRoom = 4 * RouteDetail.lineHeight

    /// The headlines of the branch's legs.
    static func lines(_ n: RouteGraph.Node) -> [RouteDetail.Line] {
        (n.legs ?? []).map { RouteDetail.Line(kind: .turn, text: $0, glyph: "·") }
    }

    /// The title, then as many headlines as fit; the selected branch shows them all.
    public static func detail(_ n: RouteGraph.Node, expanded: Bool) -> RouteDetail.Fit {
        expanded ? RouteDetail.Fit(shown: lines(n), more: 0) : RouteDetail.fit(lines(n), height: listRoom)
    }

    /// As tall as its content: the tag, the title (up to 3 lines), the headlines and "+ n more".
    public static func size(_ n: RouteGraph.Node, expanded: Bool) -> CGSize {
        let f = detail(n, expanded: expanded)
        let list = RouteDetail.height(of: f.shown) + (f.more > 0 ? RouteDetail.lineHeight : 0)
        let title = Double(RouteDetail.wrapped(n.text ?? "", width: width - 24, limit: 3)) * 20
        return CGSize(width: width, height: 26 + 16 + title + (list > 0 ? RouteDetail.listGap + list : 0))
    }

    /// Each branch under its anchor (what the branch point is shown as), left to right and never overlapping: on a row
    /// `RouteGroups.boxGap` under the lowest of `obstacles` (or of the anchors).
    public static func place(_ items: [(id: String, anchor: CGRect, size: CGSize)], below obstacles: [CGRect]) -> [String: CGRect] {
        let gap = RouteGroups.boxGap
        let top = (obstacles.isEmpty ? items.map(\.anchor) : obstacles).map(\.maxY).max().map { $0 + gap } ?? 0
        var out: [String: CGRect] = [:], x = -Double.infinity
        for i in items.sorted(by: { $0.anchor.minX < $1.anchor.minX }) {
            x = max(i.anchor.minX, x)
            out[i.id] = CGRect(x: x, y: top, width: i.size.width, height: i.size.height)
            x += i.size.width + gap
        }
        return out
    }
}
