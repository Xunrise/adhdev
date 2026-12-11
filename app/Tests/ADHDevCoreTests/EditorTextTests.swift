import Foundation
import Testing
@testable import ADHDevCore

struct EditorTextTests {
    @Test func positionsAreUTF16AndClamped() {
        let text = "a😀\nbc\n"
        let starts = TextLines.starts(text)
        #expect(starts == [0, 4, 7])
        #expect(TextLines.position(of: 5, starts: starts) == (1, 1))
        #expect(TextLines.offset(line: 1, character: 1, starts: starts, length: 7) == 5)
        #expect(TextLines.offset(line: 9, character: 0, starts: starts, length: 7) == 7)
        #expect(TextLines.offset(line: 1, character: 99, starts: starts, length: 7) == 7)
    }

    @Test func enterKeepsTheIndentAndOpensOneLevelAfterABracket() {
        #expect(EditActions.newline(after: "    let x = 1;") == "\n    ")
        #expect(EditActions.newline(after: "    fn f() {") == "\n        ")
        #expect(EditActions.newline(after: "foo(  ") == "\n    ")
    }

    @Test func outdentTakesOneLevel() {
        #expect(EditActions.outdent("        x") == "    x")
        #expect(EditActions.outdent("  x") == "x")
        #expect(EditActions.outdent("x") == "x")
    }

    @Test func commentsToggleAsOneBlock() {
        let code = ["    a", "", "    b"]
        let commented = EditActions.toggleComment(code)
        #expect(commented == ["    // a", "", "    // b"])
        #expect(EditActions.toggleComment(commented) == code)
        // A mixed selection comments everything.
        #expect(EditActions.toggleComment(["// a", "b"]) == ["// // a", "// b"])
    }

    @Test func bracketPairsLookBeforeThenAtTheCaret() {
        let text = "f(a[1]) {}"
        #expect(EditActions.bracketPair(in: text, caret: 2)! == (1, 6))   // after "(" at 1
        #expect(EditActions.bracketPair(in: text, caret: 7)! == (6, 1))   // after ")" at 6
        #expect(EditActions.bracketPair(in: text, caret: 0) == nil)
        #expect(EditActions.bracketPair(in: "(", caret: 1) == nil)
    }

    @Test func testFunctionsAreFoundInRustAndJava() {
        let rs = "mod t {\n    #[test]\n    #[ignore]\n    fn adds() {\n    }\n\n    fn helper() {}\n    #[test]\n    fn subtracts() {}\n}"
        #expect(TestFunctions.find(in: rs) == [4: "adds", 9: "subtracts"])
        #expect(TestFunctions.name(at: 5, in: rs) == "adds")
        #expect(TestFunctions.name(at: 1, in: rs) == nil)
        #expect(TestFunctions.find(in: "class A {\n    @Test\n    void pays() {\n    }\n}") == [3: "pays"])
    }

    @Test func onlyRustFilesGoToRustAnalyzer() {
        #expect(LanguageServers.languageID(for: "src/lib.rs") == "rust")
        #expect(LanguageServers.languageID(for: "PaymentService.java") == nil)
        #expect(LanguageServers.languageID(for: "README.md") == nil)
    }

    @Test func semanticTokensDecodeRelativeToThePreviousToken() {
        let text = "fn main() {\n    x\n}"
        let legend = ["keyword", "function", "variable"]
        // `fn` at 0:0, `main` 3 chars later, a variable (no colour) on line 1.
        let data = [0, 0, 2, 0, 0, 0, 3, 4, 1, 0, 1, 4, 1, 2, 0]
        let hs = SemanticTokens.decode(data, legend: legend, text: text)
        #expect(hs == [Syntax.Highlight(range: NSRange(location: 0, length: 2), kind: .keyword),
                       Syntax.Highlight(range: NSRange(location: 3, length: 4), kind: .function)])
    }

    @Test func theFileTreeListsDirectoriesFirstAndFoldsClosedOnes() {
        let tree = FileTree.build(["src/main.rs", "Cargo.toml", "src/util/mod.rs", "README.md"])
        #expect(tree.map(\.name) == ["src", "Cargo.toml", "README.md"])
        #expect(FileTree.rows(tree, expanded: []).map(\.node.path) == ["src", "Cargo.toml", "README.md"])
        let open = FileTree.rows(tree, expanded: ["src"])
        #expect(open.map(\.node.path) == ["src", "src/util", "src/main.rs", "Cargo.toml", "README.md"])
        #expect(open.map(\.depth) == [0, 1, 1, 0, 0])
        #expect(FileTree.parents(of: "src/util/mod.rs") == ["src", "src/util"])
        #expect(FileTree.parents(of: "Cargo.toml").isEmpty)
    }

    @Test func draggedLines() {
        // "ab\ncd\nef": lines start at 0, 3, 6.
        let starts = TextLines.starts("ab\ncd\nef")
        #expect(TextLines.dragged(selection: 1..<5, from: 1, starts: starts) == (0, 1))  // down from line 0 into line 1
        #expect(TextLines.dragged(selection: 1..<5, from: 4, starts: starts) == (1, 0))  // the same text, dragged upwards
        #expect(TextLines.dragged(selection: 1..<3, from: 1, starts: starts) == (0, 0))  // within a line
        #expect(TextLines.dragged(selection: 0..<3, from: 0, starts: starts) == (0, 0))  // ends at the start of line 1: not it
        #expect(TextLines.dragged(selection: 1..<7, from: 1, starts: starts) == (0, 2))
    }
}
