import Foundation
import Testing
@testable import ADHDevCore

private func pos(_ l: Int, _ c: Int) -> LSP.Position { .init(line: l, character: c) }
private func edit(_ l1: Int, _ c1: Int, _ l2: Int, _ c2: Int, _ t: String) -> LSP.TextEdit { .init(span: .init(start: pos(l1, c1), end: pos(l2, c2)), newText: t) }
private func json(_ s: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(s.utf8)) }

struct LSPEditsTests {
    /// `a😀b` is four UTF-16 units: the protocol's characters, not Swift's.
    private let text = "let a😀b = 1;\nuse a😀b;\n"

    @Test func appliesEditsLastFirstInUTF16() {
        // Given first to last: applying them in that order would shift the second.
        let edits = [edit(0, 4, 0, 8, "c"), edit(1, 4, 1, 8, "c")]
        #expect(LSP.apply(edits, to: text) == "let c = 1;\nuse c;\n")
        #expect(LSP.splices(edits, starts: TextLines.starts(text), length: text.utf16.count).map(\.range.lowerBound) == [18, 4])
    }

    @Test func editsAtOnePlaceKeepTheirOrder() {
        #expect(LSP.apply([edit(0, 0, 0, 0, "A"), edit(0, 0, 0, 0, "B"), edit(1, 0, 1, 3, "mod")], to: text) == "ABlet a😀b = 1;\nmod a😀b;\n")
    }

    @Test func aRangePastTheTextIsClamped() {
        #expect(LSP.apply([edit(9, 0, 9, 4, "!")], to: "ab") == "ab!")
    }

    @Test func oneSpliceDoesWhatTheEditsDo() throws {
        let edits = [edit(1, 4, 1, 8, "renamed"), edit(0, 4, 0, 8, "renamed")]
        let s = try #require(LSP.splice(edits, in: text))
        #expect(s.range == 4..<22)
        let ns = NSMutableString(string: text)
        ns.replaceCharacters(in: NSRange(location: s.range.lowerBound, length: s.range.count), with: s.text)
        #expect(ns as String == LSP.apply(edits, to: text))
        #expect(LSP.splice([], in: text) == nil)
    }

    @Test func offsetsFollowTheEdits() {
        let splices = LSP.splices([edit(0, 4, 0, 8, "c"), edit(1, 4, 1, 8, "c")], starts: TextLines.starts(text), length: text.utf16.count)
        #expect(LSP.map(2, through: splices) == 2)          // before both
        #expect(LSP.map(12, through: splices) == 9)         // after the first: 3 shorter
        #expect(LSP.map(6, through: splices) == 5)          // inside a replaced name: its end
        #expect(LSP.map(25, through: splices) == 19)        // after both
        // An insertion at the offset leaves it before the new text.
        #expect(LSP.map(4, through: [LSP.Splice(range: 4..<4, text: "xx")]) == 4)
    }

    @Test func decodesWorkspaceEdits() {
        let changes = LSP.workspaceEdit(json(#"""
        {"changes": {"file:///r/b.rs": [{"range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 3}}, "newText": "x"}],
                     "file:///r/a.rs": [{"range": {"start": {"line": 0, "character": 2}, "end": {"line": 0, "character": 2}}, "newText": "y"}]}}
        """#))
        #expect(changes.map(\.uri) == ["file:///r/a.rs", "file:///r/b.rs"])
        #expect(changes[1].edits == [edit(1, 0, 1, 3, "x")])
        let docs = LSP.workspaceEdit(json(#"""
        {"documentChanges": [
          {"textDocument": {"uri": "file:///r/a.rs", "version": 3}, "edits": [{"range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 1}}, "newText": "z"}]},
          {"kind": "create", "uri": "file:///r/new.rs"},
          {"textDocument": {"uri": "file:///r/a.rs", "version": 3}, "edits": [{"range": {"start": {"line": 2, "character": 0}, "end": {"line": 2, "character": 0}}, "newText": "w"}]}]}
        """#))
        #expect(docs.count == 1 && docs[0].edits.count == 2)
        #expect(LSP.workspaceEdit(nil).isEmpty)
    }

    @Test func decodesLocationsAndLinks() {
        let locs = LSP.locations(json(#"[{"uri": "file:///a", "range": {"start": {"line": 3, "character": 4}, "end": {"line": 3, "character": 9}}}]"#))
        #expect(locs == [LSP.Location(uri: "file:///a", span: .init(start: pos(3, 4), end: pos(3, 9)))])
        let links = LSP.locations(json(#"""
        [{"targetUri": "file:///b", "targetRange": {"start": {"line": 0, "character": 0}, "end": {"line": 9, "character": 0}},
          "targetSelectionRange": {"start": {"line": 2, "character": 3}, "end": {"line": 2, "character": 6}}}]
        """#))
        #expect(links.first?.span.start == pos(2, 3))
        #expect(LSP.locations(json("null")).isEmpty)
    }

    @Test func wordsAroundTheCaret() {
        #expect(LSP.wordStart(line: "    self.pri", column: 12) == 9)
        #expect(LSP.wordStart(line: "foo(", column: 4) == 4)
        #expect(LSP.wordStart(line: "let é_x", column: 7) == 4)
        #expect(LSP.word(line: "let total_sum = 1", column: 6) == "total_sum")
        #expect(LSP.word(line: "a + b", column: 1) == "a")
        #expect(LSP.word(line: "a + b", column: 2) == "")
    }
}

struct LSPAnswersTests {
    @Test func decodesACompletionListAndMakesSnippetsPlain() {
        let r = LSP.completions(json(#"""
        {"isIncomplete": true, "items": [
          {"label": "println!", "kind": 3, "insertTextFormat": 2, "textEdit": {"range": {"start": {"line": 0, "character": 4}, "end": {"line": 0, "character": 6}}, "newText": "println!(\"${1:x}\")$0"}},
          {"label": "len", "detail": "fn(&self) -> usize", "sortText": "0001", "additionalTextEdits": [{"range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 0}}, "newText": "use a;\n"}]},
          {"label": "Vec", "insertText": "Vec::new()", "filterText": "vec"}]}
        """#))
        #expect(r.incomplete)
        #expect(r.items.map(\.label) == ["println!", "len", "Vec"])
        #expect(r.items[0].edit?.newText == "println!(\"x\")")
        #expect(r.items[1].additionalEdits.count == 1 && r.items[1].sortText == "0001" && r.items[1].insertText == "len")
        #expect(r.items[2].insertText == "Vec::new()" && r.items[2].filterText == "vec")
        #expect(LSP.completions(json(#"[{"label": "a"}]"#)).items.count == 1)
    }

    @Test func snippetsAsPlainText() {
        #expect(LSP.plainSnippet("foo(${1:a}, ${2:b})$0") == "foo(a, b)")
        #expect(LSP.plainSnippet("${1|one,two|} \\$x ${2}") == "one $x ")
        #expect(LSP.plainSnippet("if ${1:cond ${2:x}} {\n\t$0\n}") == "if cond x {\n\t\n}")
    }

    @Test func completionsRankByHowTheWordMatches() {
        let items = ["spread", "Prefix", "println", "print", "apple"].map { LSP.CompletionItem(label: $0) }
        #expect(LSP.rank(items, prefix: "pr").map(\.label) == ["print", "println", "Prefix", "spread"])
        // The server's sortText orders an empty word, and ties.
        let sorted = [LSP.CompletionItem(label: "b", sortText: "1"), LSP.CompletionItem(label: "a", sortText: "2")]
        #expect(LSP.rank(sorted, prefix: "").map(\.label) == ["b", "a"])
        #expect(LSP.rank(items, prefix: "zz").isEmpty)
    }

    @Test func theNextDiagnosticWrapsRoundTheFile() {
        let all = [pos(9, 0), pos(2, 4), pos(2, 1)]
        #expect(LSP.nextDiagnostic(from: pos(2, 1), in: all, forward: true) == pos(2, 4))
        #expect(LSP.nextDiagnostic(from: pos(5, 0), in: all, forward: true) == pos(9, 0))
        #expect(LSP.nextDiagnostic(from: pos(9, 0), in: all, forward: true) == pos(2, 1))
        #expect(LSP.nextDiagnostic(from: pos(2, 4), in: all, forward: false) == pos(2, 1))
        #expect(LSP.nextDiagnostic(from: pos(0, 0), in: all, forward: false) == pos(9, 0))
        #expect(LSP.nextDiagnostic(from: pos(2, 1), in: [pos(2, 1)], forward: true) == nil)
        #expect(LSP.nextDiagnostic(from: pos(0, 0), in: [], forward: false) == nil)
    }

    @Test func inlayHintsSitAfterTheCharacterBeforeThem() {
        let text = "let 😀 = f(1);\nx\n"
        let hints = LSP.inlayHints(json(#"""
        [{"position": {"line": 0, "character": 6}, "label": ": i32", "kind": 1},
         {"position": {"line": 0, "character": 11}, "label": [{"value": "a"}, {"value": ":"}], "kind": 2, "paddingRight": true},
         {"position": {"line": 0, "character": 6}, "label": "!"},
         {"position": {"line": 1, "character": 0}, "label": "at the start"},
         {"position": {"line": 1, "character": 5}, "label": "past the end"},
         {"position": {"line": 7, "character": 1}, "label": "no such line"}]
        """#))
        #expect(hints.count == 6 && hints[1].text == "a: " && hints[1].kind == 2)
        let placed = LSP.place(hints, starts: TextLines.starts(text), length: text.utf16.count)
        // `😀` is two units, so character 6 is just after it.
        #expect(placed == [LSP.PlacedHint(offset: 6, text: ": i32!"), LSP.PlacedHint(offset: 11, text: "a: ")])
        // At a line's very end it is still on that line.
        #expect(LSP.place([.init(position: pos(1, 1), label: "x", kind: nil, paddingLeft: true, paddingRight: false)], starts: TextLines.starts(text), length: text.utf16.count)
                == [LSP.PlacedHint(offset: 16, text: " x")])
    }

    @Test func documentSymbolsFlattenWithTheirDepth() {
        let syms = LSP.symbols(json(#"""
        [{"name": "Shop", "kind": 23, "range": {"start": {"line": 0, "character": 0}, "end": {"line": 9, "character": 1}},
          "selectionRange": {"start": {"line": 0, "character": 7}, "end": {"line": 0, "character": 11}},
          "children": [{"name": "total", "kind": 6, "range": {"start": {"line": 2, "character": 4}, "end": {"line": 4, "character": 5}},
                        "selectionRange": {"start": {"line": 2, "character": 11}, "end": {"line": 2, "character": 16}}}]},
         {"name": "main", "kind": 12, "range": {"start": {"line": 11, "character": 0}, "end": {"line": 13, "character": 1}}}]
        """#))
        #expect(syms.map(\.name) == ["Shop", "total", "main"])
        #expect(syms.map(\.depth) == [0, 1, 0])
        #expect(syms[1].container == "Shop" && syms[1].position == pos(2, 11) && syms[1].uri == nil)
        #expect(syms[2].position == pos(11, 0))
    }

    @Test func workspaceSymbolsKeepTheirFile() {
        let syms = LSP.symbols(json(#"""
        [{"name": "Cart", "kind": 23, "containerName": "shop", "location": {"uri": "file:///r/src/shop.rs", "range": {"start": {"line": 4, "character": 11}, "end": {"line": 4, "character": 15}}}},
         {"name": "lazy", "kind": 12, "location": {"uri": "file:///r/src/lib.rs"}}]
        """#))
        #expect(syms.map(\.uri) == ["file:///r/src/shop.rs", "file:///r/src/lib.rs"])
        #expect(syms[0].container == "shop" && syms[0].position == pos(4, 11) && syms[1].position == pos(0, 0))
        #expect(LSP.symbolTag(23) == "struct" && LSP.symbolTag(12) == "fn")
    }

    @Test func codeActionsAndBareCommands() {
        let actions = LSP.codeActions(json(#"""
        [{"title": "Organize imports", "command": "source.organize", "arguments": [1]},
         {"title": "Add missing match arm", "kind": "quickfix", "isPreferred": true,
          "edit": {"changes": {"file:///r/a.rs": [{"range": {"start": {"line": 1, "character": 0}, "end": {"line": 1, "character": 0}}, "newText": "x"}]}}},
         {"title": "Extract", "kind": "refactor.extract", "disabled": {"reason": "select an expression"},
          "command": {"title": "Run", "command": "server.extract", "arguments": []}}]
        """#))
        #expect(actions.map(\.title) == ["Organize imports", "Add missing match arm", "Extract"])
        #expect(actions[0].command?.command == "source.organize" && actions[0].command?.arguments.count == 1 && actions[0].edit.isEmpty)
        #expect(actions[1].preferred && actions[1].kind == "quickfix" && actions[1].edit.first?.edits.count == 1 && actions[1].command == nil)
        #expect(actions[2].disabled == "select an expression" && actions[2].command?.command == "server.extract")
    }

    @Test func signatureHelpLightsTheActiveParameter() throws {
        let byName = try #require(LSP.signature(json(#"""
        {"signatures": [{"label": "fn add(a: i32, b: i32) -> i32", "parameters": [{"label": "a: i32"}, {"label": "b: i32"}]}], "activeParameter": 1}
        """#)))
        #expect(byName.active == 15..<21)
        let byOffsets = try #require(LSP.signature(json(#"""
        {"signatures": [{"label": "x", "parameters": []}, {"label": "fn f(s: &str)", "activeParameter": 0, "parameters": [{"label": [5, 12]}]}], "activeSignature": 1}
        """#)))
        #expect(byOffsets.label == "fn f(s: &str)" && byOffsets.active == 5..<12)
        // The function's own name is not taken for a parameter of the same name.
        #expect(LSP.signature(json(#"{"signatures": [{"label": "fn a(a: u8)", "parameters": [{"label": "a"}]}]}"#))?.active == 5..<6)
        #expect(LSP.signature(json(#"{"signatures": []}"#)) == nil)
        #expect(LSP.signature(json(#"{"signatures": [{"label": "fn g()"}], "activeParameter": 3}"#))?.active == nil)
    }
}
