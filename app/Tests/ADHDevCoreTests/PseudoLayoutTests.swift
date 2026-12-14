import Foundation
import Testing
@testable import ADHDevCore

private let src = [
    "use std::io;",                // 0
    "",                            // 1
    "fn add(a: u32) -> u32 {",     // 2
    "    let x = a + 1;",          // 3
    "    if x > 3 {",              // 4
    "        return 0;",           // 5
    "    }",                       // 6
    "    x",                       // 7
    "}",                           // 8
    "",                            // 9
    "fn tiny() {",                 // 10
    "    one();",                  // 11
    "}",                           // 12
]

private func step(_ s: Int, _ e: Int, _ text: String, _ depth: Int = 0) -> PseudoNode {
    PseudoNode(start: s, end: e, summary: text, depth: depth)
}

/// One section holding `add` (four steps, one an outcome) and `tiny` (one step).
private let tree = PseudoTree(summary: "file", nodes: [
    PseudoNode(start: 3, end: 13, summary: "Math", children: [
        PseudoNode(start: 3, end: 9, summary: "adds one", children: [
            step(4, 4, "x = a + 1"), step(5, 5, "if x > 3"), step(6, 6, "return 0", 1), step(8, 8, "return x"),
        ], head: "fn add(a)"),
        PseudoNode(start: 11, end: 13, summary: "calls one", children: [step(12, 12, "one")], head: "fn tiny()"),
    ]),
])

private func layout(_ zoom: Zoom, sharp: Set<Int> = [], firm: [Veil] = [], status: [String: String] = [:]) -> PseudoLayout {
    PseudoLayout.build(lines: src, tree: tree, zoom: zoom, sharp: sharp, status: status, firm: firm)
}

private func marks(_ l: PseudoLayout) -> [String] { l.marks.map { "\($0.line):\($0.col) \($0.text)" } }

struct PseudoLayoutTests {
    @Test func stepsBlurEachStepUnderItsLine() {
        let l = layout(.steps)
        #expect(l.bands == [3...3, 4...4, 5...5, 7...7])
        #expect(marks(l) == [
            "1:0 ── Math ──",  // on the blank line above the section
            "2:26 // adds one",  // after the signature
            "3:4 x = a + 1", "4:4 if x > 3", "5:12 └ return 0",  // an outcome: one level deeper, with the mark
            "7:4 return x",
            "10:14 // calls one",  // fewer than two steps: the code stays sharp
        ])
    }

    @Test func sectionsBlurEachBodyUnderTheOutline() {
        let l = layout(.sections)
        #expect(l.bands == [3...7, 11...11])
        #expect(marks(l) == ["1:0 ── Math ──", "3:4 adds one", "11:4 calls one"])
    }

    @Test func fileBlursTheSectionWholeAndTheTitleAndHeadsShareItsLines() {
        let l = layout(.file)
        #expect(l.bands == [2...12])
        // The title is on the section's first line, so the first item's head takes the next free line of the item.
        #expect(marks(l) == ["2:0 ── Math ──", "3:6 fn add(a)  adds one", "10:2 fn tiny()  calls one"])
    }

    @Test func codeBlursNothing() {
        #expect(layout(.code) == PseudoLayout())
        #expect(PseudoLayout.build(lines: src, tree: nil, zoom: .steps) == PseudoLayout())
    }

    @Test func aSharpRunLosesItsBlurAndItsPseudocodeButStaysARun() {
        let l = layout(.steps, sharp: [4])
        #expect(l.bands == [3...3, 5...5, 7...7])
        #expect(l.run(at: 4) == PseudoLayout.Run(lines: 4...4, blurred: false))
        #expect(!marks(l).contains("4:4 if x > 3") && marks(l).contains("3:4 x = a + 1"))
        #expect(l.run(at: 6) == nil)
    }

    @Test func firmRunsAreDrawnAsStepsAndWinOverClaudesRuns() {
        let piece = Veil(kind: .piece, sig: 4, from: 4, to: 5, summary: "mine")
        let l = layout(.steps, firm: [piece])
        #expect(l.bands == [4...5, 3...3, 7...7])
        #expect(marks(l).contains("4:4 mine") && !marks(l).contains("4:4 if x > 3"))
        // Firm runs show at Code zoom too.
        #expect(layout(.code, firm: [piece]).bands == [4...5])
        // A turned-sharp piece loses its summary.
        #expect(layout(.code, sharp: [4], firm: [piece]).marks.isEmpty)
    }

    @Test func aStatusStandsInForTheItemsOutline() {
        let l = layout(.steps, status: ["s0.i0": "Claude is rewriting…"])
        #expect(l.marks.first { $0.id == "s0.i0" }?.style == .note)
        #expect(marks(l).contains("2:26 // Claude is rewriting…") && !marks(l).contains("2:26 // adds one"))
    }

    @Test func aStatusStillShowsWhenItsOutlineIsInASharpRun() {
        let l = layout(.sections, sharp: [3], status: ["s0.i0": "done"])
        #expect(marks(l).contains("2:26 // done"))
    }

    @Test func editedStepsReplaceTheirText() {
        let l = PseudoLayout.build(lines: src, tree: tree, zoom: .steps, edited: ["s0.i0.t0": "x = a + 2"])
        #expect(marks(l).contains("3:4 x = a + 2"))
    }

    @Test func tabsCountAsFourColumns() {
        #expect(PseudoLayout.indent("\t\tx") == 8 && PseudoLayout.columns("a\tb") == 6)
    }
}

struct PseudoInkTests {
    private func kinds(_ text: String) -> [String: PseudoInk.Kind] {
        var out: [String: PseudoInk.Kind] = [:]
        for s in PseudoInk.spans(text) { out[(text as NSString).substring(with: s.range)] = s.kind }
        return out
    }

    @Test func controlWordsNamesStringsNumbersAndSeparators() {
        let k = kinds("no ticket → error NotFound; load_all() | \"x\" 42 a::b MAX_LEN")
        #expect(k["no"] == .keyword && k["error"] == .keyword)
        #expect(k["NotFound"] == .code && k["load_all()"] == .code && k["a::b"] == .code && k["MAX_LEN"] == .code)
        #expect(k["→"] == .quiet && k[";"] == .quiet && k["|"] == .quiet)
        #expect(k["\"x\""] == .string && k["42"] == .number)
        #expect(k["ticket"] == nil)
    }

    @Test func aStringWinsOverTheWordsInsideIt() {
        let spans = PseudoInk.spans("\"if a_b\"")
        #expect(spans.last?.kind == .string && spans.last?.range == NSRange(location: 0, length: 8))
    }
}

struct LineDiffTests {
    @Test func removedLinesComeBeforeTheAddedOnesThatReplaceThem() {
        let rows = LineDiff.lines(["a", "b", "c"], ["a", "x", "y", "c"])
        #expect(rows.map(\.kind) == [.same, .removed, .added, .added, .same])
        #expect(rows.map(\.text) == ["a", "b", "x", "y", "c"])
    }

    @Test func identicalAndEmptyInputs() {
        #expect(LineDiff.lines(["a"], ["a"]) == [.init(kind: .same, text: "a")])
        #expect(LineDiff.lines([], ["a"]).map(\.kind) == [.added])
        #expect(LineDiff.lines(["a"], []).map(\.kind) == [.removed])
    }
}

struct PseudoSpliceTests {
    @Test func theRewrittenItemGetsNewStepsAndEverythingBelowMovesByTheLineDelta() {
        // `add` grows from 7 lines to 9: its steps are the new ones, `tiny` moves down two lines.
        let t = tree.splicing(section: 0, item: 0, lineCount: 9, steps: [PseudoStep(start: 2, end: 3, text: "new", depth: 0)])
        let add = t.nodes[0].children[0], tiny = t.nodes[0].children[1]
        #expect((add.start, add.end) == (3, 11))
        #expect(add.children == [PseudoNode(start: 4, end: 5, summary: "new", depth: 0)])
        #expect((tiny.start, tiny.end, tiny.children[0].start) == (13, 15, 14))
        #expect((t.nodes[0].start, t.nodes[0].end) == (3, 15))
    }

    @Test func shrinkingMovesThemUpAndAnUnknownItemChangesNothing() {
        let t = tree.splicing(section: 0, item: 0, lineCount: 5, steps: [])
        #expect(t.nodes[0].children[1].start == 9 && t.nodes[0].children[0].children.isEmpty)
        #expect(tree.splicing(section: 3, item: 0, lineCount: 1, steps: []) == tree)
    }

    @Test func theTreeDecodesTheDaemonsShape() throws {
        let json = #"{"summary":"f","nodes":[{"start":1,"end":3,"summary":"S","children":[{"start":1,"end":3,"summary":"o","head":"fn a()","children":[{"start":2,"end":2,"summary":"x","depth":1,"children":[]}]}]}]}"#
        let t = try JSONDecoder().decode(PseudoTree.self, from: Data(json.utf8))
        #expect(t.nodes[0].children[0].head == "fn a()" && t.nodes[0].children[0].children[0].depth == 1)
        #expect(t.nodes[0].head == nil)
    }
}
