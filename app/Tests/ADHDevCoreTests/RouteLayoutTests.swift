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

    func n(_ id: String, _ kind: String, _ turn: Int?, text: String? = nil, headline: String? = nil, soFar: String? = nil, phase: String? = nil) -> RouteGraph.Node {
        .init(id: id, kind: kind, turn: turn, text: text, headline: headline, changes: nil, ev: nil, soFar: soFar, phase: phase)
    }

    @Test func groupsMergeCardsIntoTurnsPhasesAndTheSession() {
        let r = RouteGraph(nodes: [n("s1", "steer", 1, text: "Add restarts", phase: "proto"), n("l1", "leg", 1, headline: "Restarts work", soFar: "Probing restarts", phase: "proto"),
                                   n("c1-0", "ev", 1, phase: "proto"), n("e9", "ev", nil, text: "ticket moved", phase: "proto"),
                                   n("s2", "steer", 2, text: "Looks right", phase: "spec"), n("l2", "leg", 2, headline: "Spec written", phase: "spec")], edges: [])
        let g = RouteGroups(r, title: "Restarts")
        #expect(g.boxes(at: 1).map(\.label) == ["Restarts work", "Spec written"])
        #expect(g.boxes(at: 1)[0].members == ["s1", "l1", "c1-0", "e9"], "a ticket event joins the turn before it")
        #expect(g.boxes(at: 1)[0].anchor == "l1")
        #expect(g.boxes(at: 2).map(\.label) == ["Probing restarts", "Requirements"], "so far, else the phase name")
        #expect(g.boxes(at: 2).map(\.tag) == ["Prototype", "Requirements"])
        #expect(g.boxes(at: 3).map(\.label) == ["Restarts"])
        #expect(RouteGroups(RouteGraph(nodes: [], edges: []), title: "T").boxes.isEmpty)
    }

    @Test func gatesStandInForPhasesWhenNoneAreLogged() {
        let r = RouteGraph(nodes: [n("s1", "steer", 1, text: "go"), n("l1", "leg", 1, headline: "A"), n("s2", "gate", 2, text: "Feels right"), n("l2", "leg", 2, headline: "B"),
                                   n("s3", "gate", 3, text: "Approve")], edges: [])
        #expect(RouteGroups(r, title: "T").boxes(at: 2).map(\.tag) == ["Prototype", "Requirements", "Build"])
        let plain = RouteGraph(nodes: [n("s1", "steer", 1, text: "go"), n("s2", "steer", 2, text: "more")], edges: [])
        #expect(RouteGroups(plain, title: "T").boxes(at: 2).map(\.label) == ["T"], "one phase, labelled by the ticket")
    }

    /// Two phases: a busy one of narrow turns (one gate each, long labels) and a short one with a wide turn.
    func mixed() -> (RouteGraph, RouteLayout) {
        let label = String(repeating: "Gate label ", count: 6)
        var nodes: [RouteGraph.Node] = []
        for t in 1...5 { nodes.append(n("g\(t)", "gate", t, text: label, phase: "proto")) }
        nodes += [n("s7", "steer", 7, text: "go", phase: "build"), n("l7", "leg", 7, headline: "Ship", phase: "build")]
        let r = RouteGraph(nodes: nodes, edges: [])
        return (r, RouteLayout(r, notes: []))
    }

    @Test func eachBranchPicksItsOwnLevel() {
        let (r, layout) = mixed()
        let g = RouteGroups(r, title: "Session")
        let scales = stride(from: 1.0, through: 0.02, by: -0.01).map { g.visible(layout: layout, scale: $0) }
        #expect(scales.first!.boxes.isEmpty && scales.first!.cards.count == 7, "all cards at 100%")
        #expect(scales.contains { !$0.boxes.isEmpty && !$0.cards.isEmpty }, "boxes next to cards at one scale")
        #expect(scales.last!.boxes.map(\.level) == [3], "one session box at the bottom")
        // zooming out never splits: the set of visible groups only coarsens
        for (a, b) in zip(scales, scales.dropFirst()) {
            let covered = Set(a.boxes.flatMap(\.members)).union(a.cards)
            #expect(covered == Set(b.boxes.flatMap(\.members)).union(b.cards), "everything stays covered")
            for box in b.boxes { #expect(!a.boxes.contains { $0.members.count > box.members.count && Set(box.members).isSubset(of: $0.members) }) }
        }
        #expect(g.minScale(layout: layout) < ZoomLevel.floorScale)
        let top = g.visible(layout: layout, scale: g.minScale(layout: layout) + 0.001).boxes[0]
        #expect(g.scaleToSplit(top, layout: layout, from: 0.05) > 0.05)
    }

    @Test func longHeadlinesStillGiveTheTurnLevelAtAMidScale() {
        let long = String(repeating: "A very long headline about restarts ", count: 4)
        var nodes: [RouteGraph.Node] = []
        for t in 1...4 { nodes += [n("s\(t)", "steer", t, text: long), n("l\(t)", "leg", t, headline: long)] }
        let layout = RouteLayout(RouteGraph(nodes: nodes, edges: []), notes: [])
        let g = RouteGroups(RouteGraph(nodes: nodes, edges: []), title: "T")
        let seen = stride(from: 1.0, through: 0.05, by: -0.01).map { g.visible(layout: layout, scale: $0) }
        #expect(seen.contains { $0.boxes.map(\.level) == [1, 1, 1, 1] }, "turns, between cards and phases")
        #expect(RouteGroups.need(of: g.boxes(at: 1)[0]).height <= 3 * 20 + 26, "three lines at most")
    }

    @Test func aWordIsNeverBrokenAndBoxesKeepAGap() {
        let r = RouteGraph(nodes: [n("s1", "steer", 1, text: "Antidisestablishmentarianism rules", phase: "proto"), n("s2", "steer", 2, text: "Next", phase: "spec")], edges: [])
        let g = RouteGroups(r, title: "T")
        let word = g.boxes(at: 1)[0]
        #expect(RouteGroups.need(of: word).width >= Double("Antidisestablishmentarianism".count) * 8.5, "wide enough for its longest word")
        #expect(g.phaseOf == ["s1": "proto", "s2": "spec"] && word.phase == "proto" && g.boxes(at: 3)[0].phase == nil)
        let layout = RouteLayout(r, notes: [])
        let a = g.boxes(at: 1)[0], b = g.boxes(at: 1)[1]
        for scale in [0.3, 0.5, 1] {
            let fa = g.size(a, layout: layout, scale: scale), fb = g.size(b, layout: layout, scale: scale)
            let right = g.rect(a, in: layout).midX * scale + fa.width / 2, left = g.rect(b, in: layout).midX * scale - fb.width / 2
            #expect(left - right >= RouteGroups.boxGap - 0.001, "clear gap at \(scale)")
        }
    }
}
