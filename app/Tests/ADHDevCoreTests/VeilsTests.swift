import Foundation
import Testing
@testable import ADHDevCore

private func lines(_ s: String) -> [String] { s.components(separatedBy: "\n") }
private func node(_ s: Int, _ e: Int, _ summary: String, _ kids: [PseudoNode] = []) -> PseudoNode {
    PseudoNode(start: s, end: e, summary: summary, children: kids)
}
private func tree(_ nodes: PseudoNode...) -> PseudoTree { PseudoTree(summary: "file", nodes: nodes) }

/// A body long enough, and not only calls, to be blurred.
private let busy = """
    let mut total = 0;
    for item in items {
        if item.paid { total += item.price; }
    }
    let tax = total * rate;
    total + tax
"""

struct VeilsTests {
    @Test func blurBelowTheSignatureToTheClosingBracket() {
        let src = lines("fn sum(items: &[Item]) -> u32 {\n\(busy)\n}\n\nfn other() {}")
        let v = Veils.claude(tree(node(1, 8, "Totals the paid items with tax")), lines: src)
        #expect(v.map { [$0.sig, $0.from, $0.to] } == [[0, 1, 7]])
        #expect(v[0].summary == "Totals the paid items with tax" && v[0].hint == "rename?")
    }

    @Test func aFollowingItemAtTheSameIndentIsNotHidden() {
        // Claude's range runs past the block into the next fn; the block ends at its own bracket.
        let src = lines("fn sum() {\n\(busy)\n}\nfn next() {\n    a();\n}")
        let v = Veils.claude(tree(node(1, 11, "Adds up the total")), lines: src)
        #expect(v.count == 1 && v[0].to == 7)
    }

    @Test func aBlockWithoutClosingBracketEndsBeforeTheNextItem() {
        let src = lines("def total(items):\n    t = 0\n    for i in items:\n        t += i.price\n    r = t * 2\n    s = r + 1\n    return s\n\ndef other():\n    pass")
        let v = Veils.claude(tree(node(1, 10, "Totals the price")), lines: src)
        #expect(v.map { [$0.sig, $0.from, $0.to] } == [[0, 1, 6]])
    }

    @Test func theSignatureSkipsAttributesAndComments() {
        let src = lines("#[test]\n// note\nfn sum() {\n\(busy)\n}")
        let v = Veils.claude(tree(node(1, 11, "Sum")), lines: src)
        #expect(v.first?.sig == 2 && v.first?.from == 3)
    }

    @Test func aOneLineNodeIsLeftSharpInsteadOfCrashing() {
        // The prototype crashed on (sig + 1)...e with sig == e.
        let src = lines("let a = compute(b);\nlet c = 2;")
        #expect(Veils.claude(tree(node(1, 1, "One line")), lines: src).isEmpty)
        // A node of comments and attributes only: its signature falls back to the last line.
        let only = lines("// a\n// b\nfn f() {}")
        #expect(Veils.claude(tree(node(1, 2, "Notes")), lines: only).isEmpty)
    }

    @Test func rangesPastTheEndOrBeforeTheStartAreIgnored() {
        let src = lines("fn f() {\n\(busy)\n}")
        #expect(Veils.claude(tree(node(50, 60, "Gone")), lines: src).isEmpty)
        #expect(Veils.claude(tree(node(0, 0, "Zero")), lines: src).isEmpty)
        // A range running past the end is clamped.
        #expect(Veils.claude(tree(node(1, 99, "Clamped")), lines: src).first?.to == 7)
    }

    @Test func childrenAreBlurredInsteadOfTheirSection() {
        let src = lines("fn a() {\n\(busy)\n}\nfn b() {\n\(busy)\n}")
        let section = node(1, 16, "Both", [node(1, 8, "Sum a"), node(9, 16, "Sum b")])
        let v = Veils.claude(tree(section), lines: src)
        #expect(v.map(\.sig) == [0, 8])
    }

    @Test func shortAndCallOnlyBlocksStaySharp() {
        let short = lines("fn f() {\n    a();\n    let x = b();\n    c(x)\n}")
        #expect(Veils.claude(tree(node(1, 5, "Calls")), lines: short).isEmpty)
        let calls = lines("fn f() {\n    a();\n    let x = b(1);\n    c(x);\n    return d(x);\n    e()?;\n}")
        #expect(Veils.claude(tree(node(1, 7, "Calls")), lines: calls).isEmpty)
        #expect(Veils.readsWell(["    a();", "    b();", "    }", ""]))
        #expect(!Veils.readsWell(["    a();", "    b();", "    if x { y }", "    z = 1;"]))
    }

    @Test func aDocCommentThatAgreesStandsAsTheSummary() {
        let src = lines("/// Adds up the paid items.\nfn sum() {\n\(busy)\n}")
        let v = Veils.claude(tree(node(1, 11, "Totals the paid items with tax")), lines: src)
        #expect(v.count == 1 && v[0].summary == nil && v[0].hint == nil)
    }

    @Test func aDocCommentThatDisagreesGetsCommentStale() {
        let src = lines("/// Sends the invoice by mail.\n#[inline]\nfn sum() {\n\(busy)\n}")
        let v = Veils.claude(tree(node(1, 12, "Totals the paid items with tax")), lines: src)
        #expect(v.first?.summary == "Totals the paid items with tax" && v.first?.hint == "comment stale?")
        #expect(v.first?.sig == 2)
    }

    @Test func aNameUnlikeTheSummaryGetsRename() {
        let src = lines("fn frobnicate() {\n\(busy)\n}")
        #expect(Veils.claude(tree(node(1, 9, "Totals the paid items")), lines: src).first?.hint == "rename?")
        let fine = lines("fn total_items() {\n\(busy)\n}")
        #expect(Veils.claude(tree(node(1, 9, "Totals the paid items")), lines: fine).first?.hint == nil)
    }

    @Test func wordHelpers() {
        #expect(Veils.declName("pub async fn load_all(x: u8)") == "load_all")
        #expect(Veils.declName("    let x = 3;") == nil)
        #expect(Veils.agree("loadAll", "Loads everything") && !Veils.agree("loadAll", "Sends mail"))
        #expect(Veils.docComment(["/** Does a thing. And more.", " * more */", "fn x() {"], above: 2) == "Does a thing.")
    }

    @Test func firmVeilsWinOverClaudesBlocks() {
        let src = lines("fn a() {\n\(busy)\n}\nfn b() {\n\(busy)\n}")
        let section = node(1, 16, "Both", [node(1, 8, "Sum a"), node(9, 16, "Sum b")])
        let firm = Veil(sig: 3, from: 3, to: 5, summary: "mine")
        let v = Veils.compute(tree: tree(section), lines: src, firm: [firm])
        #expect(v.map(\.sig) == [3, 8] && v[0] == firm)
        #expect(Veils.compute(tree: nil, lines: src, firm: [firm]) == [firm])
        #expect(Veils.compute(tree: nil, lines: src).isEmpty)
    }

    @Test func atLineFindsTheTightestBlock() {
        let outer = Veil(sig: 0, from: 1, to: 20, summary: "o")
        let inner = Veil(sig: 5, from: 6, to: 8, summary: "i")
        #expect([outer, inner].at(line: 7) == inner)
        #expect([outer, inner].at(line: 0) == outer && [outer, inner].at(line: 21) == nil)
    }
}

struct VeilStateTests {
    let v = Veil(sig: 4, from: 5, to: 9, summary: "s")

    @Test func blurredUnlessTheCursorIsInTheBlock() {
        let s = VeilState()
        #expect(s.isBlurred(v, caretLine: nil) && s.isBlurred(v, caretLine: 3) && s.isBlurred(v, caretLine: 10))
        #expect(!s.isBlurred(v, caretLine: 4) && !s.isBlurred(v, caretLine: 9))
    }

    @Test func theEyeTurnsABlurredBlockSharpAndBack() {
        var s = VeilState()
        s.toggle(v, caretLine: 0)
        #expect(!s.isBlurred(v, caretLine: 0))
        s.toggle(v, caretLine: 0)
        #expect(s.isBlurred(v, caretLine: 0))
    }

    @Test func aSharpBlockUnderTheCursorCanBeBlurred() {
        var s = VeilState()
        s.toggle(v, caretLine: 6)
        #expect(s.isBlurred(v, caretLine: 6))
        s.toggle(v, caretLine: 6)
        #expect(!s.isBlurred(v, caretLine: 6))
    }

    @Test func showAllThenReset() {
        var s = VeilState()
        s.toggle(v, caretLine: 6)
        s.showAll()
        #expect(!s.isBlurred(v, caretLine: 0))
        s.toggle(v, caretLine: 0)  // sharp by zR, so the toggle blurs it
        #expect(s.isBlurred(v, caretLine: 0))
        s.reset()
        #expect(s == VeilState() && s.isBlurred(v, caretLine: 0))
    }
}
