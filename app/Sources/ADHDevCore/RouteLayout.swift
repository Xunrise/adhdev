import Foundation

/// How much of the route the canvas shows, from its scale.
public enum ZoomLevel: Equatable, Sendable {
    case far, route, close

    public static let farBelow = 0.45
    public static let closeFrom = 1.4

    public init(scale: Double) { self = scale < Self.farBelow ? .far : scale >= Self.closeFrom ? .close : .route }
}

/// Where the canvas puts things, in canvas points: the route left to right by time on one row, unasked legs on a row
/// below it, the evidence of a leg under it, notes where the user dropped them.
public struct RouteLayout: Equatable, Sendable {
    public static let gap = 40.0
    public static let rowGap = 30.0
    public static let noteSize = CGSize(width: 190, height: 110)

    public static func size(of kind: String) -> CGSize {
        switch kind {
        case "gate": CGSize(width: 90, height: 32)
        case "steer": CGSize(width: 160, height: 56)
        case "leg": CGSize(width: 240, height: 132)
        default: CGSize(width: 200, height: 36)
        }
    }

    public let nodes: [String: CGRect]
    public let notes: [Int: CGRect]
    /// Everything, for fitting the view.
    public let bounds: CGRect

    /// `route` nodes arrive in time order; the spine keeps it. Evidence hanging off a leg is stacked under that leg.
    public init(_ route: RouteGraph, notes: [Note]) {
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
            rects[n.id] = CGRect(x: l.minX + 24, y: l.maxY + 16 + Double(k) * (s.height + 8), width: s.width, height: s.height)
        }
        var out: [Int: CGRect] = [:]
        var next = 0.0
        for n in notes {
            let s = Self.noteSize
            if let nx = n.x, let ny = n.y { out[n.id] = CGRect(x: nx, y: ny, width: s.width, height: s.height) }
            else { out[n.id] = CGRect(x: x + Self.gap, y: next, width: s.width, height: s.height); next += s.height + 20 }
        }
        self.nodes = rects; self.notes = out
        self.bounds = (Array(rects.values) + Array(out.values)).reduce(CGRect.null) { $0.union($1) }
    }
}
