import Testing
@testable import ADHDevCore

struct MarkdownTests {
    @Test func eachBlockKind() {
        let md = """
        # Title
        Some *text*
        over two lines.

        - one
        - two
          wrapped
        * three

        1. first
        2) second

        > quoted
        > more

        ```swift
        let x = 1
        ```
        ## Sub
        """
        #expect(MD.blocks(md) == [
            .heading(level: 1, text: "Title"),
            .paragraph("Some *text*\nover two lines."),
            .bullets(["one", "two wrapped", "three"]),
            .numbered(["first", "second"]),
            .quote("quoted\nmore"),
            .code(lang: "swift", lines: ["let x = 1"], isDiff: false),
            .heading(level: 2, text: "Sub"),
        ])
    }

    @Test func notEveryHashIsAHeading() {
        #expect(MD.blocks("#hashtag\n####### seven\n-not a bullet") == [.paragraph("#hashtag\n####### seven\n-not a bullet")])
    }

    @Test func codeIsNeverTrimmed() {
        let md = "```\n\n    indented  \n\ttab\n\n```"
        #expect(MD.blocks(md) == [.code(lang: nil, lines: ["", "    indented  ", "\ttab", ""], isDiff: false)])
        // Blank lines inside a fence do not split it, markdown inside is not parsed, an unclosed fence runs on.
        #expect(MD.blocks("```\n# not a heading\n\n- not a bullet") == [.code(lang: nil, lines: ["# not a heading", "", "- not a bullet"], isDiff: false)])
    }

    @Test func diffsAreDetected() {
        #expect(MD.blocks("```diff\nplain\n```") == [.code(lang: "diff", lines: ["plain"], isDiff: true)])
        #expect(MD.isDiff(lang: "", lines: ["@@ -1 +1 @@", " a"]))
        #expect(MD.isDiff(lang: "", lines: ["-old", "+new", " same", ""]))
        #expect(!MD.isDiff(lang: "", lines: ["+only", " a"]))
        #expect(!MD.isDiff(lang: "sh", lines: ["-v", "+x", "echo hi"]))
        #expect([MD.diffLine("+a"), MD.diffLine("-a"), MD.diffLine("@@ x"), MD.diffLine(" a"), MD.diffLine("+++ b/f")] == [.added, .removed, .hunk, .context, .context])
    }

    @Test func foldsAtSevenLines() {
        let l = (1...7).map(String.init)
        #expect(Tuning.Battle.codeFoldLines == 7)
        #expect(MD.fold(l).hidden == 0)
        // One over the limit is shown whole: "show 1 more line" saves nothing.
        #expect(MD.fold(l + ["8"]).hidden == 0)
        let f = MD.fold(l + ["8", "9"])
        #expect(f.shown == l && f.hidden == 2)
    }

    @Test func questionsComeFromParagraphsAndBullets() {
        let md = """
        # Is this a heading question?
        Done. Should I push now? Or wait.

        - Which branch?
        - not one
        1. Really **sure?**

        > quoted question?

        ```
        what is this?
        ```
        See https://x.io/a?b=1 for more.
        """
        #expect(MD.questions(md) == ["Should I push now?", "Which branch?", "Really sure?"])
    }

    @Test func questionsAreDeduplicated() {
        #expect(MD.questions("Ok?\n\nOk?\n\n- Ok?") == ["Ok?"])
        #expect(MD.questions("No questions here.").isEmpty)
    }

    @Test func plainStripsMarkdown() {
        let md = "# Head\n**Bold** and `code` and [a link](http://x.y) plus snake_case_word.\n\n- item _one_\n\n```\nhidden\n```\n[[say]] tail"
        #expect(MD.plain(md) == "Head Bold and code and a link plus snake_case_word. item one tail")
        #expect(MD.plain("") == "")
    }

    @Test func badges() {
        let b = MD.badges("Is it ok? Yes.\n\n```\nlet a = 1 2 3 4\n```\nthree more words")
        #expect(b == MD.Badges(questions: 1, words: 7, hasCode: true))
        #expect(MD.badges("plain") == MD.Badges(questions: 0, words: 1, hasCode: false))
    }
}
