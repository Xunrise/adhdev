import Testing
@testable import ADHDevCore

struct RouteDetailTests {
    func ch(_ t: String, _ status: String = "shipped", unasked: Bool = false) -> RouteGraph.Change { .init(text: t, status: status, unasked: unasked, found: false) }
    func leg(_ id: String, _ turn: Int, _ changes: [RouteGraph.Change], phase: String = "build") -> RouteGraph.Node {
        .init(id: id, kind: "leg", turn: turn, text: nil, headline: "Headline \(turn)", changes: changes, ev: nil, soFar: nil, phase: phase)
    }
    func ev(_ id: String, _ text: String, _ ok: String = "ok") -> RouteGraph.Node { .init(id: id, kind: "ev", turn: 1, text: text, headline: nil, changes: nil, ev: ok, soFar: nil, phase: "build") }
    var rows: [RouteDetail.Line] { (1...4).map { RouteDetail.Line(kind: .row, text: "row \($0)", status: "shipped") } }

    @Test func everythingShowsWhenItFits() {
        let f = RouteDetail.fit(rows, height: 4 * RouteDetail.rowHeight)
        #expect(f.shown == rows && f.more == 0)
    }

    @Test func whatDoesNotFitBecomesMoreAndKeepsRoomForIt() {
        let f = RouteDetail.fit(rows, height: 3 * RouteDetail.rowHeight)
        #expect(f.shown.count == 2 && f.more == 2, "one line of room goes to the + n more")
        #expect(RouteDetail.fit(rows, height: 5).shown.isEmpty && RouteDetail.fit(rows, height: 5).more == 4)
        #expect(RouteDetail.fit([], height: 0) == .init(shown: [], more: 0))
    }

    @Test func moreSpaceNeverShowsFewerLines() {
        var last = 0
        for h in stride(from: 0.0, through: 140, by: 4) {
            let n = RouteDetail.fit(rows, height: h).shown.count
            #expect(n >= last); last = n
        }
    }

    @Test func aLegListsItsRowsThenWhatWasChecked() {
        let l = RouteDetail.lines(leg: leg("l1", 1, [ch("A"), ch("B", "partial", unasked: true)]), evidence: [ev("e1", "tests pass"), ev("e2", "no go", "found")])
        #expect(l.map(\.kind) == [.row, .row, .evidence, .evidence])
        #expect(l[1].tag == .notAsked && l[1].tone == .warn && l[2].glyph == "✓" && l[3].glyph == "!")
    }

    @Test func aPhaseListsCountsThenItsTurns() {
        let legs = [leg("l1", 1, [ch("A"), ch("B", unasked: true)]), leg("l2", 2, [ch("C", "partial")])]
        let l = RouteDetail.lines(phaseOf: legs, turns: ["Headline 1", "Headline 2"])
        #expect(l.map(\.text) == ["2 shipped · 1 not asked for", "Headline 1", "Headline 2"])
        #expect(RouteDetail.lines(phaseOf: [], turns: []).isEmpty)
    }

    @Test func aLegCardSpendsItsHeightOnHeadlineThenRowsThenEvidence() {
        let l = RouteDetail.lines(leg: leg("l1", 1, [ch("A"), ch("B")]), evidence: [ev("e1", "ok")])
        let small = RouteDetail.plan(headline: "Short", unasked: false, lines: l, width: 220, height: 84)
        #expect(small.headlineLines == 1 && small.fit.shown.count == 1 && small.fit.more == 2)
        let tall = RouteDetail.plan(headline: "Short", unasked: false, lines: l, width: 220, height: 168)
        #expect(tall.fit.more == 0, "all rows and the evidence fit")
        let full = RouteDetail.plan(headline: String(repeating: "word ", count: 30), unasked: true, lines: l, width: 220, height: nil)
        #expect(full.fit.more == 0 && full.tag && full.headlineLines == 3 && full.full > tall.full - 1)
    }

    @Test func boxesAreAsTallAsTheirContentAndNoMore() {
        let nodes = [RouteGraph.Node(id: "s1", kind: "steer", turn: 1, text: "go", headline: nil, changes: nil, ev: nil, soFar: nil, phase: "build"),
                     leg("l1", 1, [ch("A"), ch("B"), ch("C")]), ev("e1", "ok")]
        let r = RouteGraph(nodes: nodes, edges: [.init(from: "l1", to: "e1", kind: "evidence")])
        let layout = RouteLayout(r, notes: []), g = RouteGroups(r, title: "T")
        let t = g.boxes(at: 1)[0]
        #expect(g.details[t.id]?.count == 4)
        let wide = g.size(t, layout: layout, scale: 0.45)
        let full = g.expanded(t, width: wide.width)
        #expect(wide.height <= full.height, "never taller than its content")
        let big = g.size(t, layout: layout, scale: 3)
        #expect(big.height == g.expanded(t, width: big.width).height, "a roomy box is exactly as tall as its content, never emptier")
        // the room it has decides the lines: every line when roomy, fewer plus a count when tight
        #expect(g.detail(t, layout: layout, scale: 3).more == 0)
        let tight = g.detail(t, layout: layout, scale: 0.3)
        #expect(tight.more == 0 || tight.shown.count < 4)
    }
}
