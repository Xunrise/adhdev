import Foundation
import Testing
@testable import ADHDevCore

@Suite struct RouteBranchTests {
    func node(_ id: String, _ kind: String, turn: Int? = nil, text: String? = nil, inherited: Bool? = nil, legs: [String]? = nil) -> RouteGraph.Node {
        .init(id: id, kind: kind, turn: turn, text: text, headline: nil, changes: nil, ev: nil, at: "t", legs: legs, inherited: inherited)
    }

    var parent: RouteGraph {
        RouteGraph(nodes: [node("s1", "steer", turn: 1, text: "go"), node("l1", "leg", turn: 1), node("s2", "steer", turn: 2, text: "more"),
                           node("bB-1", "branch", turn: 1, text: "Branch of A-1: go", legs: ["One", "Two"])],
                   edges: [.init(from: "s1", to: "l1", kind: "route"), .init(from: "l1", to: "s2", kind: "route"), .init(from: "l1", to: "bB-1", kind: "branch")])
    }

    @Test func aBranchNodeIsNotPartOfTheLayoutOrTheGroups() {
        let l = RouteLayout(parent, notes: []), g = RouteGroups(parent, title: "A-1")
        #expect(l.nodes["bB-1"] == nil && l.nodes.count == 3)
        #expect(g.boxes.allSatisfy { !$0.members.contains("bB-1") } && g.boxes(at: 3).first?.members == ["s1", "l1", "s2"])
    }

    @Test func aBranchShowsItsTitleAndAsManyHeadlinesAsFit() {
        let n = node("b", "branch", text: "Branch", legs: ["a", "b", "c", "d", "e", "f"])
        let f = RouteBranches.detail(n, expanded: false)
        #expect(f.shown.count == 3 && f.more == 3, "room for 4 lines: 3 and \"+ 3 more\"")
        #expect(RouteBranches.detail(n, expanded: true).shown.count == 6)
        #expect(RouteBranches.size(n, expanded: true).height > RouteBranches.size(n, expanded: false).height)
        #expect(RouteBranches.size(node("b", "branch", text: "x"), expanded: false).height < RouteBranches.size(n, expanded: false).height, "no headlines, no list")
    }

    @Test func branchesSitUnderEverythingAndNeverOverlap() {
        let a = CGRect(x: 100, y: 0, width: 190, height: 60), b = CGRect(x: 160, y: 0, width: 190, height: 60), c = CGRect(x: 900, y: 0, width: 190, height: 60)
        let size = CGSize(width: RouteBranches.width, height: 90)
        let low = CGRect(x: 0, y: 300, width: 80, height: 100)
        let r = RouteBranches.place([("b", b, size), ("a", a, size), ("c", c, size)], below: [a, b, c, low])
        let all = ["a", "b", "c"].map { r[$0]! }
        #expect(all.allSatisfy { $0.minY >= low.maxY + RouteGroups.boxGap }, "below the lowest thing")
        for (i, x) in all.enumerated() { for y in all[(i + 1)...] { #expect(!x.intersects(y)) } }
        #expect(r["a"]!.minX == 100 && r["b"]!.minX > r["a"]!.maxX && r["c"]!.minX == 900, "pushed right of a neighbour, otherwise under its anchor")
    }

    @Test func theStripShowsTheParentsStepsDimmedBeforeItsOwn() {
        let route = RouteGraph(nodes: [node("s1", "steer", turn: 1, text: "go", inherited: true), node("l1", "leg", turn: 1, inherited: true),
                                       node("s2", "gate", turn: 2, text: "Feels right", inherited: true), node("s5", "steer", turn: 5, text: "own")], edges: [])
        let items = RouteStrip.items([], route: route)
        #expect(items.map(\.turn) == [1, 2] && items.allSatisfy(\.inherited))
        #expect(items.map(\.kind) == [.say, .gate])
        #expect(RouteStrip.items([], route: RouteGraph(nodes: [node("s5", "steer", turn: 5, text: "own")], edges: [])).isEmpty)
    }

    @Test func theDaemonsBranchFieldsDecode() throws {
        let json = #"{"nodes":[{"id":"s1","kind":"steer","turn":1,"at":"x","inherited":true},{"id":"bB-1","kind":"branch","turn":1,"key":"B-1","text":"T","legs":["One"],"phase":"build"}],"edges":[],"parent":"A-1"}"#
        let r = try Board.decoder.decode(RouteGraph.self, from: Data(json.utf8))
        #expect(r.parent == "A-1" && r.nodes[0].inherited == true && r.nodes[1].key == "B-1" && r.nodes[1].legs == ["One"] && r.nodes[1].inherited == nil)
    }
}
