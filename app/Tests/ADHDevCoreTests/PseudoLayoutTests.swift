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
            "1:0 adds one",  // on the blank line above the item; the section's title has no other blank line to go to
            "3:4 x = a + 1", "4:4 if x > 3", "5:12 └ return 0",  // an outcome: one level deeper, with the mark
            "7:4 return x",
            "9:0 calls one",  // fewer than two steps: the code stays sharp, the outline still shows
        ])
        #expect(l.marks.filter { $0.style == .outline }.map(\.rows) == [1, 1])
        #expect(l.marks.first { $0.text == "x = a + 1" }?.rows == 1)
    }

    @Test func theTitleMovesUpALineForTheOutlineAndAnItemWithNoBlankLineAboveHasNone() {
        // A second blank line above `add` takes the title; `tiny` sits right under `add`'s closing brace.
        var lines = src
        lines.insert("", at: 1)
        lines.remove(at: 10)
        let t = PseudoTree(summary: "", nodes: [PseudoNode(start: 4, end: 13, summary: "Math", children: [
            PseudoNode(start: 4, end: 10, summary: "adds one", children: [step(5, 5, "a"), step(6, 6, "b")], head: "fn add(a)"),
            PseudoNode(start: 11, end: 13, summary: "calls one", children: [step(12, 12, "one")], head: "fn tiny()"),
        ])])
        let l = PseudoLayout.build(lines: lines, tree: t, zoom: .steps)
        #expect(marks(l).prefix(2) == ["1:0 ── Math ──", "2:0 adds one"])
        #expect(!marks(l).contains { $0.hasSuffix("calls one") })
    }

    @Test func aLongStepMayWrapOntoTheLinesOfItsRun() {
        let wide = PseudoTree(summary: "", nodes: [PseudoNode(start: 3, end: 9, summary: "", children: [
            PseudoNode(start: 3, end: 9, summary: "adds", children: [step(4, 6, "x"), step(8, 8, "y")], head: "fn add(a)"),
        ])])
        let l = PseudoLayout.build(lines: src, tree: wide, zoom: .steps)
        #expect(l.marks.filter { $0.style == .step }.map(\.rows) == [3, 1])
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
        let piece = Veil(kind: .piece, from: 4, to: 5, summary: "mine")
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
        #expect(marks(l).contains("1:0 // Claude is rewriting…") && !marks(l).contains("1:0 adds one"))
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

struct PseudoUnitsTests {
    private static let rust = """
    use std::io;

    /// Adds.
    fn add(a: u32) -> u32 {
        a + 1
    }

    const N: u32 = 1;

    impl Thing {
        fn get(&self) -> u32 {
            self.0
        }
    }
    """

    private func unit(_ s: Int, _ e: Int, _ code: String = "x") -> PseudoUnit { PseudoUnit(start: s, end: e, code: code) }

    @Test func itemsAreFunctionsAndTypesWithTheirDocsButNotContainersOrOneLiners() {
        let (units, listing) = PseudoUnits.of(Self.rust, path: "a.rs")
        #expect(units.map(\.lines) == [2...5, 10...12])
        #expect(units[0].code == "/// Adds.\nfn add(a: u32) -> u32 {\n    a + 1\n}")
        #expect(listing == "3| fn add(a: u32) -> u32 {\n8| const N: u32 = 1;\n10| impl Thing {\n11|   fn get(&self) -> u32 {\n")
        #expect(PseudoUnits.of("# notes", path: "a.md").units.isEmpty)
    }

    @Test func theItemsOnScreenComeFirstThenTheNearestOnes() {
        let units = [unit(0, 9), unit(10, 19), unit(20, 29), unit(30, 39), unit(40, 49), unit(80, 90)]
        let order = PseudoUnits.ordered(units, visible: 25...42).map(\.start)
        #expect(order == [20, 30, 40, 10, 0, 80])
        #expect(PseudoUnits.ordered(units, visible: 0...5).map(\.start) == [0, 10, 20, 30, 40, 80])
    }

    @Test func answersAreKeyedByTheItemsTextSoAnEditOnlyLosesTheEditedItem() {
        let a = "fn a() {\n    x();\n}", b = "fn b() {\n    y();\n}"
        let results = [a: ItemPseudo(head: "fn a()", outline: "does a", steps: [PseudoStep(start: 2, end: 2, text: "x", depth: 0)]),
                       b: ItemPseudo(head: "fn b()", outline: "does b", steps: [])]
        let t = PseudoUnits.tree([unit(0, 2, a), unit(4, 6, b)], results: results, sections: nil, lineCount: 7)
        #expect(t.nodes.count == 1 && t.nodes[0].summary.isEmpty, "one untitled section until Claude's are in")
        let items = t.nodes[0].children
        #expect(items.map(\.head) == ["fn a()", "fn b()"])
        #expect(items[0].children == [PseudoNode(start: 2, end: 2, summary: "x", depth: 0)])
        // `a` moved down three lines with its text unchanged: same answer at its new place. `b` was edited: a placeholder.
        let moved = PseudoUnits.tree([unit(3, 5, a), unit(7, 9, b + " ")], results: results, sections: nil, lineCount: 10)
        let again = moved.nodes[0].children
        #expect(again[0].children[0].start == 5 && (again[0].start, again[0].end) == (4, 6))
        #expect(!PseudoUnits.answered(again[1]) && again[1].summary.isEmpty && again[1].children.isEmpty)
    }

    @Test func sectionsStartAtTheirFirstItemAndNeverCutOneInTwo() {
        let units = [unit(2, 5), unit(7, 9), unit(11, 14)]
        let secs = FileSections(summary: "f", sections: [.init(start: 3, title: "One"), .init(start: 9, title: "Inside"), .init(start: 12, title: "Two")])
        let t = PseudoUnits.tree(units, results: [:], sections: secs, lineCount: 16)
        #expect(t.nodes.map(\.summary) == ["One", "Two"])
        #expect(t.nodes.map { $0.start...$0.end } == [1...11, 12...16], "the first reaches the top; a start inside an item is dropped")
        #expect(t.nodes.map(\.children.count) == [2, 1] && t.summary == "f")
    }
}
