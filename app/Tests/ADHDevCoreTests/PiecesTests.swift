import Foundation
import Testing
@testable import ADHDevCore

private let src = ["fn a() {", "    one();", "}", "", "fn b() {", "    two();", "    three();", "}", "", "fn c() {", "}"]

struct PiecesTests {
    @Test func aPieceStaysWhereItWasWhileItsFirstLineMatches() {
        let p = Piece(start: 4, end: 7, first: "fn b() {")
        #expect(p.placed(in: src) == 4...7)
    }

    @Test func linesAboveMoveItAndItIsFoundAgainByItsFirstLine() {
        let p = Piece(start: 4, end: 7, first: "fn b() {")
        let moved = ["// new", "// lines"] + src
        #expect(p.placed(in: moved) == 6...9)
        #expect(p.placed(in: Array(src.dropFirst(3))) == 1...4)
    }

    @Test func theNearestMatchWinsWhenTheFirstLineRepeats() {
        let lines = ["    x();", "    x();", "    y();", "    x();", "    x();"]
        #expect(Piece(start: 2, end: 3, first: "x();").placed(in: lines) == 1...2)
        #expect(Piece(start: 4, end: 4, first: "x();").placed(in: lines) == 4...4)
    }

    @Test func indentationDoesNotMatter() {
        #expect(Piece(start: 0, end: 1, first: "        one();").placed(in: ["one();", "x"]) == 0...1)
    }

    @Test func aPieceWhoseFirstLineIsGoneHasNoPlace() {
        #expect(Piece(start: 4, end: 7, first: "fn gone() {").placed(in: src) == nil)
        #expect(Piece(start: 40, end: 42, first: "fn b() {").placed(in: src) == 4...6, "found past the saved start, cut at the end of the file")
    }

    @Test func theEndIsKeptAsALengthAndCutAtTheEnd() {
        #expect(Piece(start: 9, end: 20, first: "fn c() {").placed(in: src) == 9...10)
    }

    @Test func theCardSaysSummarisingWhileAwaitedAndWhenClaudeFailed() {
        #expect(Piece(start: 0, end: 1, first: "x").card == "summarising…")
        #expect(Piece(start: 0, end: 1, first: "x", summary: "").card == "no summary: Claude failed")
        #expect(Piece(start: 0, end: 1, first: "x", summary: "Does b").card == "Does b")
    }

    @Test func veilsAreBlurredWholeAndMissingPiecesAreLeftOut() {
        let a = Piece(id: 1, start: 4, end: 7, first: "fn b() {", summary: "Does b")
        let gone = Piece(id: 2, start: 0, end: 1, first: "fn gone() {", summary: "x")
        let v = Pieces.veils([a, gone], lines: src)
        #expect(v == [Veil(kind: .piece, sig: 4, from: 4, to: 7, summary: "Does b")])
    }

    @Test func piecesWinOverClaudesBlocksThroughCompute() {
        let body = (0..<8).map { "    if x\($0) { y\($0) += 1; }" }
        let lines = ["fn big() {"] + body + ["}"]
        let tree = PseudoTree(summary: "f", nodes: [PseudoNode(start: 1, end: 10, summary: "Counts things")])
        let claude = Veils.compute(tree: tree, lines: lines)
        #expect(claude.count == 1 && claude[0].kind == .claude)
        let mine = Pieces.veils([Piece(id: 1, start: 3, end: 5, first: lines[3], summary: "Mine")], lines: lines)
        let both = Veils.compute(tree: tree, lines: lines, firm: mine)
        #expect(both == mine)
    }

    @Test func overlappingFindsThePiecesAnewOneReplaces() {
        let a = Piece(id: 1, start: 0, end: 2, first: "fn a() {")
        let b = Piece(id: 2, start: 4, end: 7, first: "fn b() {")
        #expect(Pieces.overlapping([a, b], lines: src, range: 2...4) == [a, b])
        #expect(Pieces.overlapping([a, b], lines: src, range: 3...3).isEmpty)
        #expect(Pieces.new(5...6, lines: src) == Piece(start: 5, end: 6, first: "    two();"))
    }

    @Test func aBlurredPieceStaysBlurredUnderTheCursorUntilToggled() {
        let v = Veil(kind: .piece, sig: 4, from: 4, to: 7, summary: "x")
        var s = VeilState()
        #expect(!s.isBlurred(v, caretLine: 5))
        s.blur(v)
        #expect(s.isBlurred(v, caretLine: 5))
        s.toggle(v, caretLine: 5)
        #expect(!s.isBlurred(v, caretLine: 5))
    }
}
