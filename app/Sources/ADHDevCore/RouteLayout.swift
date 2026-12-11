import Foundation

/// How much of the route the canvas shows, from its scale. Text keeps its size at every scale; zoom moves and
/// spaces the cards and decides how much of each is shown.
public enum ZoomLevel: Equatable, Sendable {
    case far, route, close

    /// The canvas never zooms out past this: the layout leaves every card room for its text from here on.
    public static let floorScale = 0.5
    public static let farBelow = 0.75
    public static let closeFrom = 1.6
    /// Pinching in past this on a selected card opens its chat.
    public static let chatFrom = 2.5

    public init(scale: Double) { self = scale < Self.farBelow ? .far : scale >= Self.closeFrom ? .close : .route }
}

/// Where the canvas puts things, in canvas points: the route left to right by time on one row, unasked legs on a row
/// below it, the evidence of a leg under it, notes where the user dropped them. A card needs `minSize` on screen;
/// its canvas size is that over the floor scale, so nothing overlaps at any scale the canvas allows.
public struct RouteLayout: Equatable, Sendable {
    static let k = 1 / ZoomLevel.floorScale
    public static let gap = 40.0 * k
    public static let rowGap = 24.0 * k

    /// What a card needs on screen to hold its text at its normal size.
    public static func minSize(of kind: String) -> CGSize {
        switch kind {
        case "gate": CGSize(width: 110, height: 34)
        case "steer": CGSize(width: 190, height: 60)
        case "leg": CGSize(width: 220, height: 84)
        case "note": CGSize(width: 200, height: 104)
        default: CGSize(width: 220, height: 34)
        }
    }

    static func size(of kind: String) -> CGSize { let m = minSize(of: kind); return CGSize(width: m.width * k, height: m.height * k) }
    public static var noteSize: CGSize { size(of: "note") }

    /// A card's frame on screen: it grows with the scale (never past what its canvas rect gives, so nothing overlaps)
    /// up to a bounded size, so text sits in a frame that is neither cramped nor vast.
    public static func frame(of kind: String, scale: Double) -> CGSize {
        let m = minSize(of: kind), c = size(of: kind)
        return CGSize(width: min(c.width * scale, m.width * 1.5), height: min(c.height * scale, m.height * 2))
    }

    public let nodes: [String: CGRect]
    public let notes: [Int: CGRect]
    /// Everything, for fitting the view.
    public let bounds: CGRect

    /// `route` nodes arrive in time order; the spine keeps it. Evidence hanging off a leg is stacked under that leg.
    public init(_ route: RouteGraph, notes: [Note]) {
        let route = route.withoutBranches
        let hanging = Dictionary(route.edges.filter { $0.kind == "evidence" }.map { ($0.to, $0.from) }, uniquingKeysWith: { a, _ in a })
        let unasked = Set(route.edges.filter { $0.kind == "unasked" }.map(\.to))
        let legH = Self.size(of: "leg").height
        let lowRow = legH + Self.rowGap
        var rects: [String: CGRect] = [:]
        var x = 0.0
        for n in route.nodes where hanging[n.id] == nil {
            let s = Self.size(of: n.kind)
            let top = unasked.contains(n.id) ? lowRow : 0
            rects[n.id] = CGRect(x: x, y: top + (legH - s.height) / 2, width: s.width, height: s.height)
            x += s.width + Self.gap
        }
        var used: [String: Int] = [:]
        for n in route.nodes {
            guard let leg = hanging[n.id], let l = rects[leg] else { continue }
            let s = Self.size(of: n.kind), k = used[leg, default: 0]
            used[leg] = k + 1
            let indent = 24 * Self.k // under its leg, never wider than it, so a turn's span ends where its leg does
            rects[n.id] = CGRect(x: l.minX + indent, y: l.maxY + 16 * Self.k + Double(k) * (s.height + 8 * Self.k), width: min(s.width, l.width - indent), height: s.height)
        }
        var out: [Int: CGRect] = [:]
        var next = 0.0
        for n in notes {
            let s = Self.noteSize
            if let nx = n.x, let ny = n.y { out[n.id] = CGRect(x: nx, y: ny, width: s.width, height: s.height) }
            else { out[n.id] = CGRect(x: x + Self.gap, y: next, width: s.width, height: s.height); next += s.height + 20 * Self.k }
        }
        self.nodes = rects; self.notes = out
        self.bounds = (Array(rects.values) + Array(out.values)).reduce(CGRect.null) { $0.union($1) }
    }
}

/// Which card a switch between the chat and the canvas lands on, and which chat message a card stands for.
public enum RouteJump {
    /// Where the canvas opens from the chat: the newest leg, else the newest node.
    public static func current(_ route: RouteGraph) -> String? {
        (route.nodes.last { $0.kind == "leg" } ?? route.nodes.last)?.id
    }

    /// The leg of a turn (a change-card row's card), if the route has one.
    public static func leg(ofTurn turn: Int, in route: RouteGraph) -> String? {
        route.nodes.first { $0.kind == "leg" && $0.turn == turn }?.id
    }

    public static func turn(of node: String, in route: RouteGraph) -> Int? {
        route.nodes.first { $0.id == node }?.turn
    }

    /// The chat message of a card: what you said is `p<turn>`, what Claude did `t<turn>`. A turn that is not loaded
    /// lands on the nearest loaded one.
    public static func message(for node: String, in route: RouteGraph, loaded: [Int]) -> String? {
        guard let n = route.nodes.first(where: { $0.id == node }), let turn = n.turn,
              let near = loaded.min(by: { abs($0 - turn) < abs($1 - turn) }) else { return nil }
        return (n.kind == "steer" || n.kind == "gate" ? "p" : "t") + String(near)
    }
}
