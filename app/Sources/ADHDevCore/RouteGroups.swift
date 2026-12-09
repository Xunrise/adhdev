import Foundation

/// The route zoomed out: cards merge into turn boxes, turns into phase boxes, phases into one session box. Each box
/// has a short label and is drawn spanning its members; which level shows is decided by what still holds its label
/// at the constant text size.
public struct RouteGroups: Equatable, Sendable {
    public struct Box: Equatable, Identifiable, Sendable {
        public let id: String
        /// 1 turn, 2 phase, 3 session.
        public let level: Int
        public let label: String
        /// The phase name on a phase box.
        public let tag: String?
        /// The cards (level 0 ids) it spans.
        public let members: [String]
        /// The card the chat opens on for a turn box.
        public let anchor: String?
    }

    public static let phaseNames = ["proto": "Prototype", "spec": "Requirements", "plan": "Plan", "build": "Build", "ship": "Ship"]
    /// Without logged phase changes, a gate says the next phase has begun.
    static let gates = [("feels right", "spec"), ("write them", "plan"), ("approve", "build"), ("ship it", "ship")]

    public let boxes: [Box]

    public init(_ route: RouteGraph, title: String) {
        // turns: a node without one (a ticket event) joins the turn before it
        var keys: [Int] = [], last: Int?
        for n in route.nodes { if let t = n.turn { last = t }; keys.append(last ?? route.nodes.compactMap(\.turn).first ?? 0) }
        var order: [Int] = []
        for k in keys where !order.contains(k) { order.append(k) }
        let nodes = order.map { k in route.nodes.enumerated().filter { keys[$0.offset] == k }.map(\.element) }
        let logged = route.nodes.contains { $0.phase != nil }
        var derived: String? = (!logged && route.nodes.contains { n in Self.gate(n) != nil }) ? "proto" : nil
        let phases: [String?] = nodes.map { g in
            if logged { return (g.first { $0.kind == "leg" } ?? g[0]).phase }
            if let next = g.compactMap(Self.gate).first { derived = next }
            return derived
        }
        var out: [Box] = order.enumerated().map { i, k in
            let g = nodes[i]
            let leg = g.first { $0.kind == "leg" }, say = g.first { $0.kind == "steer" || $0.kind == "gate" }
            let label = leg?.headline ?? say?.text ?? g[0].text ?? ""
            return Box(id: "t\(k)", level: 1, label: label, tag: nil, members: g.map(\.id), anchor: (leg ?? say ?? g[0]).id)
        }
        var runs: [[Int]] = []
        for i in order.indices { if i > 0, phases[i] == phases[i - 1] { runs[runs.count - 1].append(i) } else { runs.append([i]) } }
        for (n, run) in runs.enumerated() {
            let name = phases[run[0]].flatMap { Self.phaseNames[$0] }
            let soFar = run.flatMap { nodes[$0] }.compactMap(\.soFar).last
            out.append(Box(id: "p\(n)", level: 2, label: soFar ?? name ?? title, tag: name, members: run.flatMap { nodes[$0].map(\.id) }, anchor: nil))
        }
        out.append(Box(id: "s", level: 3, label: title, tag: nil, members: route.nodes.map(\.id), anchor: nil))
        boxes = route.nodes.isEmpty ? [] : out
    }

    private static func gate(_ n: RouteGraph.Node) -> String? {
        guard n.kind == "gate" else { return nil }
        let t = (n.text ?? "").lowercased()
        return gates.first { t.hasPrefix($0.0) }?.1
    }

    public func boxes(at level: Int) -> [Box] { boxes.filter { $0.level == level } }

    /// Where a box is: the cards it spans, with room round them.
    public func rect(_ box: Box, in layout: RouteLayout) -> CGRect {
        box.members.compactMap { layout.nodes[$0] }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -RouteLayout.gap / 2, dy: -RouteLayout.gap / 2)
    }

    /// What a label takes on screen at the constant text size (headline font, wrapping at 240, a tag line when it has one).
    public static func need(of box: Box) -> CGSize {
        let w = Double(box.label.count) * 8.5, lines = ceil(w / 216)
        return CGSize(width: min(240, w + 24), height: lines * 20 + 26 + (box.tag == nil ? 0 : 16))
    }

    /// A box on screen: as wide as its span, as tall as its span or its label needs. Boxes of a level sit side by
    /// side, so growing taller never collides.
    public func size(_ box: Box, layout: RouteLayout, scale: Double) -> CGSize {
        let r = rect(box, in: layout)
        return CGSize(width: r.width * scale, height: max(r.height * scale, Self.need(of: box).height))
    }

    /// Cards hold their text from the floor scale up; a box holds its label when its span is as wide as the label needs.
    public func holds(_ level: Int, layout: RouteLayout, scale: Double) -> Bool {
        if level == 0 { return scale >= ZoomLevel.floorScale }
        return boxes(at: level).allSatisfy { b in
            let r = rect(b, in: layout), n = Self.need(of: b)
            return r.width * scale >= n.width
        }
    }

    /// The level shown at `scale`: the most detailed one whose pieces all hold their text.
    public func visibleLevel(layout: RouteLayout, scale: Double) -> Int {
        boxes.isEmpty ? 0 : (0...2).first { holds($0, layout: layout, scale: scale) } ?? 3
    }

    /// The scale below which even the session box cannot hold its label.
    public func minScale(layout: RouteLayout) -> Double {
        guard let s = boxes(at: 3).first else { return ZoomLevel.floorScale }
        return min(ZoomLevel.floorScale, max(0.02, Self.need(of: s).width / max(rect(s, in: layout).width, 1)))
    }

    /// The scale at which zooming in from `scale` first shows a more detailed level.
    public func scaleToSplit(layout: RouteLayout, from scale: Double) -> Double {
        let now = visibleLevel(layout: layout, scale: scale)
        var s = scale
        while s < 3, visibleLevel(layout: layout, scale: s) >= now, now > 0 { s *= 1.05 }
        return min(3, s * 1.05)
    }
}
