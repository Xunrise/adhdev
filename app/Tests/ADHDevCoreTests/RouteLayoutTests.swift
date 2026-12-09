import Foundation
import Testing
@testable import ADHDevCore

@Suite struct RouteLayoutTests {
    func node(_ id: String, _ kind: String) -> RouteGraph.Node { .init(id: id, kind: kind, turn: nil, text: nil, headline: nil, changes: nil, ev: nil) }
    func note(_ id: Int, x: Double? = nil, y: Double? = nil) -> Note {
        .init(id: id, key: "K", title: "n", lines: [], was: [], pinned: true, suggested: false, away: false, by: "you", turn: nil, x: x, y: y)
    }
    func edge(_ a: String, _ b: String, _ k: String) -> RouteGraph.Edge { .init(from: a, to: b, kind: k) }

    var graph: RouteGraph {
        RouteGraph(nodes: [node("s1", "steer"), node("l1", "leg"), node("c1-0", "ev"), node("c1-1", "ev"), node("s2", "steer"), node("l2", "leg"), node("s3", "gate")],
                   edges: [edge("s1", "l1", "route"), edge("l1", "c1-0", "evidence"), edge("l1", "c1-1", "evidence"), edge("l1", "s2", "route"),
                           edge("s2", "l2", "unasked"), edge("l2", "s3", "route")])
    }

    @Test func spineRunsLeftToRightByTime() {
        let l = RouteLayout(graph, notes: [])
        let xs = ["s1", "l1", "s2", "l2", "s3"].map { l.nodes[$0]!.minX }
        #expect(xs == xs.sorted() && Set(xs).count == 5)
        #expect(l.nodes["s1"]!.midY == l.nodes["l1"]!.midY, "one row")
    }

    @Test func unaskedLegsAndEvidenceGetTheirOwnRows() {
        let l = RouteLayout(graph, notes: [])
        #expect(l.nodes["l2"]!.minY > l.nodes["l1"]!.maxY, "unasked leg below the route")
        #expect(l.nodes["c1-0"]!.minY >= l.nodes["l1"]!.maxY && l.nodes["c1-1"]!.minY >= l.nodes["c1-0"]!.maxY, "evidence stacked under its leg")
    }

    @Test func notesKeepXYAndOthersLandPastTheRoute() {
        let l = RouteLayout(graph, notes: [note(1, x: -50, y: 700), note(2), note(3)])
        #expect(l.notes[1]!.origin == CGPoint(x: -50, y: 700))
        let end = l.nodes.values.map(\.maxX).max()!
        #expect(l.notes[2]!.minX > end && l.notes[3]!.minX > end)
    }

    @Test func nothingOverlaps() {
        let l = RouteLayout(graph, notes: [note(1), note(2), note(3)])
        let all = Array(l.nodes.values) + Array(l.notes.values)
        for (i, a) in all.enumerated() { for b in all[(i + 1)...] { #expect(!a.intersects(b)) } }
    }

    @Test func framesHoldTheirTextAndNeverOverlapAtAnyScale() {
        let l = RouteLayout(graph, notes: [note(1), note(2)])
        var kinds = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0.kind) })
        kinds["n1"] = "note"; kinds["n2"] = "note"
        var rects = l.nodes; rects["n1"] = l.notes[1]; rects["n2"] = l.notes[2]
        for scale in [ZoomLevel.floorScale, 0.75, 1, 1.6, 3] {
            let frames = rects.map { id, r in
                let f = RouteLayout.frame(of: kinds[id]!, scale: scale), m = RouteLayout.minSize(of: kinds[id]!)
                #expect(f.width >= m.width && f.height >= m.height, "text room at \(scale)")
                return CGRect(x: r.minX * scale, y: r.minY * scale, width: f.width, height: f.height)
            }
            for (i, a) in frames.enumerated() { for b in frames[(i + 1)...] { #expect(!a.intersects(b), "overlap at \(scale)") } }
        }
    }

    @Test func zoomLevelThresholds() {
        #expect(ZoomLevel(scale: 0.2) == .far)
        #expect(ZoomLevel(scale: ZoomLevel.farBelow - 0.001) == .far)
        #expect(ZoomLevel(scale: ZoomLevel.farBelow) == .route)
        #expect(ZoomLevel(scale: 1) == .route)
        #expect(ZoomLevel(scale: ZoomLevel.closeFrom) == .close)
        #expect(ZoomLevel(scale: 3) == .close)
    }

    @Test func jumpsMapCardsToMessages() {
        var g = graph
        g = RouteGraph(nodes: [.init(id: "s5", kind: "steer", turn: 5, text: nil, headline: nil, changes: nil, ev: nil),
                               .init(id: "l5", kind: "leg", turn: 5, text: nil, headline: nil, changes: nil, ev: nil),
                               .init(id: "e9", kind: "ev", turn: nil, text: nil, headline: nil, changes: nil, ev: nil)], edges: [])
        #expect(RouteJump.current(g) == "l5")
        #expect(RouteJump.leg(ofTurn: 5, in: g) == "l5" && RouteJump.leg(ofTurn: 6, in: g) == nil)
        #expect(RouteJump.message(for: "s5", in: g, loaded: [4, 5]) == "p5")
        #expect(RouteJump.message(for: "l5", in: g, loaded: [4, 5]) == "t5")
        #expect(RouteJump.message(for: "l5", in: g, loaded: [7, 9]) == "t7", "nearest loaded turn")
        #expect(RouteJump.message(for: "e9", in: g, loaded: [5]) == nil && RouteJump.message(for: "l5", in: g, loaded: []) == nil)
        #expect(RouteJump.current(RouteGraph(nodes: [], edges: [])) == nil)
    }
}
