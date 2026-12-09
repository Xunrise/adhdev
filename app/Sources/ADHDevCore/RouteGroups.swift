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
        /// The ticket phase (`proto`...`ship`) the box is in; nil for the session box or a route without phases.
        public let phase: String?
        /// The cards (level 0 ids) it spans.
        public let members: [String]
        /// The card the chat opens on for a turn box.
        public let anchor: String?
    }

    public static let phaseOrder = ["proto", "spec", "plan", "build", "ship"]
    public static let phaseNames = ["proto": "Prototype", "spec": "Requirements", "plan": "Plan", "build": "Build", "ship": "Ship"]
    /// Without logged phase changes, a gate says the next phase has begun.
    static let gates = [("feels right", "spec"), ("write them", "plan"), ("approve", "build"), ("ship it", "ship")]

    public let boxes: [Box]
    /// The phase of each card.
    public let phaseOf: [String: String]
    /// What each box can list beyond its label: a turn its leg's rows and checks, a phase its counts and turns.
    public let details: [String: [RouteDetail.Line]]

    public init(_ route: RouteGraph, title: String) {
        let route = route.withoutBranches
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
            return Box(id: "t\(k)", level: 1, label: label, tag: nil, phase: phases[i], members: g.map(\.id), anchor: (leg ?? say ?? g[0]).id)
        }
        var runs: [[Int]] = []
        for i in order.indices { if i > 0, phases[i] == phases[i - 1] { runs[runs.count - 1].append(i) } else { runs.append([i]) } }
        for (n, run) in runs.enumerated() {
            let name = phases[run[0]].flatMap { Self.phaseNames[$0] }
            let soFar = run.flatMap { nodes[$0] }.compactMap(\.soFar).last
            out.append(Box(id: "p\(n)", level: 2, label: soFar ?? name ?? title, tag: name, phase: phases[run[0]], members: run.flatMap { nodes[$0].map(\.id) }, anchor: nil))
        }
        out.append(Box(id: "s", level: 3, label: title, tag: nil, phase: nil, members: route.nodes.map(\.id), anchor: nil))
        boxes = route.nodes.isEmpty ? [] : out
        let byId = Dictionary(route.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var det: [String: [RouteDetail.Line]] = [:]
        for b in out {
            if b.level == 1, let leg = b.members.compactMap({ byId[$0] }).first(where: { $0.kind == "leg" }) {
                let ev = route.edges.filter { $0.kind == "evidence" && $0.from == leg.id }.compactMap { byId[$0.to] }
                det[b.id] = RouteDetail.lines(leg: leg, evidence: ev)
            } else if b.level == 2 {
                let legs = b.members.compactMap { byId[$0] }.filter { $0.kind == "leg" }
                let turns = out.filter { $0.level == 1 && Set($0.members).isSubset(of: b.members) }.map(\.label)
                det[b.id] = RouteDetail.lines(phaseOf: legs, turns: turns)
            }
        }
        details = det
        var of: [String: String] = [:]
        for (i, g) in nodes.enumerated() { if let p = phases[i] { for n in g { of[n.id] = p } } }
        phaseOf = of
    }

    private static func gate(_ n: RouteGraph.Node) -> String? {
        guard n.kind == "gate" else { return nil }
        let t = (n.text ?? "").lowercased()
        return gates.first { t.hasPrefix($0.0) }?.1
    }

    public func boxes(at level: Int) -> [Box] { boxes.filter { $0.level == level } }

    /// Where a box is: the cards it spans, with room round them.
    public func rect(_ box: Box, in layout: RouteLayout) -> CGRect {
        box.members.compactMap { layout.nodes[$0] }.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: 0, dy: -RouteLayout.gap / 2)
    }

    /// What a label takes on screen at the constant text size: wrapped to at most 3 lines (longer ones end in an
    /// ellipsis), so a long label never needs more than `maxWidth`.
    public static let maxWidth = 190.0
    /// The clear space kept between neighbouring boxes on screen, whatever the scale.
    public static let boxGap = 28.0
    static let charWidth = 8.5
    public static func need(of box: Box) -> CGSize {
        let w = Double(box.label.count) * charWidth
        // a word is never broken: the box is at least as wide as the longest one
        let word = Double(box.label.split(separator: " ").map(\.count).max() ?? 0) * charWidth + 24
        let width = max(word, min(w + 24, min(maxWidth, max(110, w / 3 + 24))))
        return CGSize(width: width, height: headHeight(box, width: width))
    }

    /// The label and tag at the constant size in a box `width` wide (the label wraps to at most 3 lines).
    public static func headHeight(_ box: Box, width: Double) -> Double {
        // the heavy 16pt label runs wider than the average character: leave 15% so a line never overflows
        let lines = min(3, ceil(Double(box.label.count) * charWidth * 1.15 / max(width - 24, 40)))
        return lines * 20 + 26 + (box.tag == nil ? 0 : 16)
    }

    /// A box on screen: as wide as its span, as tall as its content (label, then what lists fit) up to its span, so
    /// a box never stands empty. Boxes of a level sit side by side, so height never collides.
    public func size(_ box: Box, layout: RouteLayout, scale: Double) -> CGSize {
        let r = rect(box, in: layout), w = max(0, r.width * scale - Self.boxGap)
        let head = Self.headHeight(box, width: max(w, Self.need(of: box).width)), list = details[box.id] ?? []
        let full = head + (list.isEmpty ? 0 : RouteDetail.listGap + RouteDetail.height(of: list) + 4)
        // boxes of different turns never share a column, so one may grow taller than its span: up to 0.8 of its width
        return CGSize(width: w, height: max(head, min(max(r.height * scale, w * 0.8), full)))
    }

    /// The lines a box shows in the room it has.
    public func detail(_ box: Box, layout: RouteLayout, scale: Double) -> RouteDetail.Fit {
        let s = size(box, layout: layout, scale: scale), head = Self.headHeight(box, width: max(s.width, Self.need(of: box).width))
        return RouteDetail.fit(details[box.id] ?? [], height: s.height - head - RouteDetail.listGap - 4)
    }

    /// A selected box in full: at least `minWidth` wide, tall enough for every line.
    public func expanded(_ box: Box, width: Double, minWidth: Double = 300) -> CGSize {
        let w = max(width, minWidth), list = details[box.id] ?? []
        return CGSize(width: w, height: Self.headHeight(box, width: w) + (list.isEmpty ? 0 : RouteDetail.listGap + RouteDetail.height(of: list) + 4))
    }

    /// A box fits when its span is as wide as its label needs.
    public func fits(_ box: Box, layout: RouteLayout, scale: Double) -> Bool {
        rect(box, in: layout).width * scale - Self.boxGap >= Self.need(of: box).width
    }

    /// What shows at a scale: boxes, and the cards of turns that can show them.
    public struct Visible: Equatable, Sendable {
        public let boxes: [Box]
        public let cards: Set<String>
    }

    func children(of box: Box) -> [Box] {
        boxes.filter { $0.level == box.level - 1 && Set($0.members).isSubset(of: box.members) }
    }

    /// Each group on its own: it shows its children when every child can hold its label (cards hold their text from
    /// the floor scale up), otherwise it shows as one box. Different branches can sit at different levels, and
    /// zooming out only ever merges.
    public func visible(layout: RouteLayout, scale: Double) -> Visible {
        var shown: [Box] = [], cards = Set<String>()
        func show(_ b: Box) {
            if b.level == 1 {
                if scale >= ZoomLevel.floorScale { cards.formUnion(b.members) } else { shown.append(b) }
                return
            }
            let kids = children(of: b)
            if !kids.isEmpty, kids.allSatisfy({ fits($0, layout: layout, scale: scale) }) { kids.forEach(show) } else { shown.append(b) }
        }
        if let top = boxes(at: 3).first { show(top) }
        return Visible(boxes: shown, cards: cards)
    }

    /// The scale below which even the session box cannot hold its label.
    public func minScale(layout: RouteLayout) -> Double {
        guard let s = boxes(at: 3).first else { return ZoomLevel.floorScale }
        return min(ZoomLevel.floorScale, max(0.02, (Self.need(of: s).width + Self.boxGap) / max(rect(s, in: layout).width, 1)))
    }

    /// The scale at which zooming in from `scale` first splits `box`.
    public func scaleToSplit(_ box: Box, layout: RouteLayout, from scale: Double) -> Double {
        var s = scale
        while s < 3, visible(layout: layout, scale: s).boxes.contains(where: { $0.id == box.id }) { s *= 1.05 }
        return min(3, s * 1.05)
    }
}
