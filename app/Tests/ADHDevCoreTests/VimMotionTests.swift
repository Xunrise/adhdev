import Foundation
import Testing
@testable import ADHDevCore

struct VimMotionTests {
    private func go(_ m: Vim.Motion, _ n: Int, _ text: String, _ at: Int) -> Int {
        VimMotion.apply(m, count: n, in: text, from: at).offset
    }

    private func go(_ m: Vim.Motion, _ text: String, _ at: Int) -> Int { go(m, 1, text, at) }

    @Test func leftAndRightStayOnTheLine() {
        let t = "ab\ncd"
        #expect(go(.right, t, 0) == 1)
        #expect(go(.right, 5, t, 0) == 1, "stops on the last character")
        #expect(go(.left, t, 3) == 3, "does not wrap to the line above")
        #expect(go(.left, 9, t, 4) == 3)
    }

    @Test func rightOnAnEmptyLineStays() {
        #expect(go(.right, "\n\nx", 1) == 1)
    }

    @Test func horizontalMovesStepWholeCharacters() {
        let t = "a😀b"
        #expect(go(.right, t, 1) == 3)
        #expect(go(.left, t, 3) == 1)
    }

    @Test func downAndUpKeepTheGoalColumn() {
        let t = "abcdef\nab\nabcdef"
        let a = VimMotion.apply(.down, count: 1, in: t, from: 5, goal: nil)
        #expect(a.offset == 8 && a.goal == 5, "short line: the last column")
        let b = VimMotion.apply(.down, count: 1, in: t, from: a.offset, goal: a.goal)
        #expect(b.offset == 15 && b.goal == 5, "back out to the goal column")
        #expect(go(.up, 9, t, 15) == 5, "clamped at the first line, column kept")
    }

    @Test func downStopsAtTheLastLine() {
        let t = "a\nb\n"
        #expect(go(.down, 9, t, 0) == 2, "the empty line after the final newline is not a line")
    }

    @Test func wordMotions() {
        let t = "foo bar.baz  qux"
        #expect(go(.wordForward, t, 0) == 4)
        #expect(go(.wordForward, 2, t, 0) == 7, "punctuation is a word of its own")
        #expect(go(.wordForward, 3, t, 0) == 8)
        #expect(go(.wordForward, 9, t, 0) == t.utf16.count - 1, "stops on the last character")
        #expect(go(.wordBack, t, 4) == 0)
        #expect(go(.wordBack, t, 8) == 7)
        #expect(go(.wordBack, 3, t, 13) == 4)
        #expect(go(.wordBack, t, 0) == 0)
    }

    @Test func wordsStopAtEmptyLines() {
        let t = "ab\n\ncd"
        #expect(go(.wordForward, t, 0) == 3)
        #expect(go(.wordForward, t, 3) == 4)
        #expect(go(.wordBack, t, 4) == 3)
        #expect(go(.wordBack, t, 3) == 0)
    }

    @Test func wordForwardAtTheEndOfTextWithATrailingNewline() {
        #expect(go(.wordForward, 5, "foo\n", 0) == 2)
    }

    @Test func lineEnds() {
        let t = "  fn x()\n\n    \nz"
        #expect(go(.lineStart, t, 5) == 0)
        #expect(go(.firstNonBlank, t, 5) == 2)
        #expect(go(.lineEnd, t, 0) == 7)
        #expect(go(.lineEnd, t, 9) == 9, "empty line")
        #expect(go(.firstNonBlank, t, 11) == 13, "all blank: its last column")
    }

    @Test func absoluteLines() {
        let t = "a\n  b\nc\n"
        #expect(go(.line(1), t, 5) == 0)
        #expect(go(.line(2), t, 0) == 4, "lands on the first non-blank")
        #expect(go(.line(99), t, 0) == 6)
        #expect(go(.lastLine, t, 0) == 6)
        #expect(go(.lastLine, "", 0) == 0)
    }

    private static let source = """
    //! module
    use a;

    /// Doc.
    #[derive(Debug)]
    struct A {
        x: i32,
    }

    // plain
    fn b() {
        let y = 1;
    }
    """

    @Test func itemStartsGroupDocsAndAttributesWithTheirItem() {
        #expect(VimMotion.itemStarts(Self.source) == [0, 1, 3, 9])
    }

    @Test func itemMotions() {
        let t = Self.source
        let starts = TextLines.starts(t)
        #expect(go(.itemNext, t, starts[0]) == starts[1])
        #expect(go(.itemNext, 2, t, starts[0]) == starts[3])
        #expect(go(.itemNext, t, starts[5]) == starts[9], "from inside an item")
        #expect(go(.itemNext, t, starts[9]) == starts[12], "no more items: the last line")
        #expect(go(.itemPrev, t, starts[9]) == starts[3])
        #expect(go(.itemPrev, t, starts[6]) == starts[3], "from inside: this item's start")
        #expect(go(.itemPrev, t, starts[3]) == starts[1])
        #expect(go(.itemPrev, 9, t, starts[1]) == 0, "none before: the top")
    }

    @Test func givenStopsReplaceTheItems() {
        let t = Self.source
        let starts = TextLines.starts(t)
        let at = { (m: Vim.Motion, from: Int) in VimMotion.apply(m, count: 1, in: t, from: starts[from], stops: [2, 6]).offset }
        #expect(at(.itemNext, 0) == starts[2] && at(.itemNext, 2) == starts[6] && at(.itemPrev, 6) == starts[2])
        #expect(at(.itemNext, 6) == starts[6] && at(.itemPrev, 2) == starts[2], "past the ends: stay put")
        #expect(VimMotion.apply(.itemNext, count: 5, in: t, from: 0, stops: [2, 6]).offset == starts[6], "a count stops at the last one")
    }

    @Test func searchIsLiteralAndSmartCase() {
        let t = "Foo foo FOO"
        #expect(VimMotion.search("foo", in: t, from: 0, forward: true) == 4, "lower case ignores case")
        #expect(VimMotion.search("Foo", in: t, from: 4, forward: true) == 0, "a capital matches case, and wraps")
        #expect(VimMotion.search("foo", in: t, from: 4, forward: true) == 8)
        #expect(VimMotion.search("a.b", in: "axb a.b", from: 0, forward: true) == 4, "not a regex")
    }

    @Test func searchBackwardsWrapsAndMisses() {
        let t = "ab ab"
        #expect(VimMotion.search("ab", in: t, from: 3, forward: false) == 0)
        #expect(VimMotion.search("ab", in: t, from: 0, forward: false) == 3, "wraps to the end")
        #expect(VimMotion.search("zz", in: t, from: 0, forward: true) == nil)
        #expect(VimMotion.search("", in: t, from: 0, forward: true) == nil)
        #expect(VimMotion.search("ab", in: "ab", from: 0, forward: true) == 0, "the only match, found again by wrapping")
    }

    @Test func scrollLines() {
        #expect(VimMotion.scrollLines(.halfDown, rows: 40, count: 1) == 20)
        #expect(VimMotion.scrollLines(.halfUp, rows: 40, count: 2) == -40)
        #expect(VimMotion.scrollLines(.pageDown, rows: 40, count: 1) == 38)
        #expect(VimMotion.scrollLines(.pageUp, rows: 1, count: 1) == -1)
    }
}
