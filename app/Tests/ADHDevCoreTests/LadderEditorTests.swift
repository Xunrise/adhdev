import Foundation
import Testing
@testable import ADHDevCore

private func fixture(_ name: String, _ ext: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

private func tree(_ name: String) throws -> PseudoTree {
    try JSONDecoder().decode(PseudoTree.self, from: Data(try fixture(name, "json").utf8))
}

private func lines(_ source: String) -> [String] { source.components(separatedBy: "\n") }

private func node(_ s: Int, _ e: Int, _ kids: [PseudoNode] = []) -> PseudoNode {
    PseudoNode(start: s, end: e, summary: "n\(s)", children: kids)
}

struct ProjectionTests {
    let java = lines((try? fixture("PaymentService", "java")) ?? "")

    private func project(_ zoom: Zoom, _ toggled: Set<String> = []) throws -> Projection {
        let t = try tree("payment-service-pseudo")
        return Projection.build(lines: lines(try fixture("PaymentService", "java")), tree: t, zoom: zoom, toggled: toggled)
    }

    @Test func fileZoomShowsOnlyTheFileLine() throws {
        let p = try project(.file)
        #expect(p.rows.count == 1)
        #expect(p.text == "▸ Payment service: validates, fraud-checks and books payments; totals and settles held ones.")
    }

    @Test func nodeIsOpenWhenDepthIsBelowZoom() throws {
        let sections = try project(.sections)
        // File line, then the four sections, closed; the lines between sections are bare blanks or brackets or imports.
        let summaries = sections.rows.filter { if case .summary = $0.kind { return true } else { return false } }
        #expect(summaries.map(\.depth) == [0, 1, 1, 1, 1])
        #expect(summaries.dropFirst().allSatisfy { $0.kind == .summary(open: false) })
        let steps = try project(.steps)
        #expect(steps.rows.contains { $0.depth == 2 && $0.kind == .summary(open: false) || $0.depth == 2 && $0.kind == .summary(open: true) })
    }

    @Test func aCodeRowMapsBackToTheSourceAndSummaryRowsDoNot() throws {
        let src = "a {\n  x\n}\n"
        let starts = TextLines.starts(src)
        let p = Projection.build(lines: lines(src), tree: PseudoTree(summary: "f", nodes: [node(1, 3)]), zoom: .steps, toggled: [])
        let code = try #require(p.rows.first { $0.kind == .code && $0.line == 1 })
        #expect(p.sourceOffset(forDisplay: code.range.location + 1, lineStarts: starts) == 4 + 1)
        #expect(p.sourceOffset(forDisplay: 0, lineStarts: starts) == nil)
    }

    @Test func clickingFlipsOneNodeAndTheFlipSurvivesOtherToggles() throws {
        let base = try project(.sections)
        let first = try #require(base.rows.first { $0.depth == 1 && $0.id != nil && $0.kind == .summary(open: false) })
        let id = try #require(first.id)
        let opened = try project(.sections, [id])
        #expect(opened.rows.count > base.rows.count)
        #expect(opened.rows.first { $0.id == id }?.kind == .summary(open: true))
        // The rest keeps its ids when this one is open: toggling a later node still hits that node.
        let later = try #require(base.rows.last { $0.depth == 1 && $0.id != nil })
        let both = try project(.sections, [id, try #require(later.id)])
        #expect(both.rows.first { $0.id == later.id }?.kind == .summary(open: true))
        // At a higher zoom a toggle closes an open node.
        let closed = try project(.steps, [id])
        #expect(closed.rows.first { $0.id == id }?.kind == .summary(open: false))
    }

    @Test func uncoveredLinesBecomeOneClosedGapRowThatOpensOnClick() throws {
        // Section 18..31 has children 21..25 and 27..31; lines 18-20 are uncovered, line 26 is blank.
        let p = try project(.sections, ["r.0"])
        let gap = try #require(p.rows.first { $0.id?.hasPrefix("r.0.g") == true })
        #expect(gap.kind == .gap(open: false))
        #expect(gap.line == 17)
        #expect((p.text as NSString).substring(with: gap.range).hasSuffix("⋯ 3 lines"))
        let opened = try project(.sections, ["r.0", try #require(gap.id)])
        let code = opened.rows.filter { $0.kind == .code }
        #expect(code.map(\.line) == [17, 18, 19])
        #expect((opened.text as NSString).substring(with: code[1].range) == java[18])
    }

    @Test func gapsOfBlanksAndBracketsAreDropped() {
        let src = ["a {", "", "    }", "", "b {", "  x = 1", "}"]
        let t = PseudoTree(summary: "f", nodes: [node(1, 2), node(5, 7)])
        let rows = Projection.build(lines: src, tree: t, zoom: .sections, toggled: []).rows
        // Line 3-4 sit between the two sections: a blank and a bracket, so no gap row.
        #expect(rows.allSatisfy { if case .gap = $0.kind { return false } else { return true } })
        let withCode = Projection.build(lines: ["a {", "x", "b {", "  y", "}"], tree: PseudoTree(summary: "f", nodes: [node(1, 1), node(3, 5)]), zoom: .sections, toggled: [])
        #expect(withCode.rows.filter { if case .gap = $0.kind { return true } else { return false } }.count == 1)
    }

    @Test func rangesAreUTF16WithNonASCIIText() {
        let src = ["let s = \"héllo 😀\"", "let t = 1"]
        let t = PseudoTree(summary: "naïve 😀 file", nodes: [PseudoNode(start: 1, end: 2, summary: "ünïcode 😀")])
        let p = Projection.build(lines: src, tree: t, zoom: .code, toggled: [])
        let ns = p.text as NSString
        #expect(p.rows.map { ns.substring(with: $0.range) } == ["▾ naïve 😀 file", "  ▾ ünïcode 😀", src[0], src[1]])
        // 😀 is two UTF-16 units: the mark length counts units, not characters.
        #expect(p.rows[0].markLength == 2)
        #expect(p.rows[1].range.length == ("  ▾ ünïcode 😀" as NSString).length)
        #expect(p.rows[3].range.location + p.rows[3].range.length == ns.length)
    }

    @Test func rowAtFindsTheRowAnOffsetFallsOn() throws {
        let p = try project(.sections)
        for (i, r) in p.rows.enumerated() {
            #expect(p.row(at: r.range.location) == r)
            #expect(p.row(at: r.range.location + r.range.length) == r)   // the newline belongs to its row
            #expect(p.rows.firstIndex(of: p.row(at: r.range.location)!) == i)
        }
        #expect(p.row(at: -1) == nil)
    }

    @Test func summaryRowsCarryTheirStartLine() throws {
        let p = try project(.sections)
        let t = try tree("payment-service-pseudo")
        let summaries = p.rows.filter { if case .summary = $0.kind { return $0.depth == 1 } else { return false } }
        #expect(summaries.map(\.line) == t.nodes.map { $0.start - 1 })
    }
}

struct PseudoRangesTests {
    @Test func claudesRealRangesValidateAsTheyAre() throws {
        let t = try tree("payment-service-pseudo")
        let n = lines(try fixture("PaymentService", "java")).count
        #expect(PseudoRanges.validate(t.nodes, within: 1, n) == t.nodes)
        let rs = try tree("pseudo-rs-pseudo")
        #expect(PseudoRanges.validate(rs.nodes, within: 1, lines(try fixture("pseudo", "rs")).count) == rs.nodes)
    }

    @Test func rangesOutsideTheFileAreDropped() {
        #expect(PseudoRanges.validate([node(1, 5), node(8, 12), node(0, 3), node(4, 2)], within: 1, 10) == [node(1, 5)])
    }

    @Test func rangesOverlappingASiblingAreDropped() {
        #expect(PseudoRanges.validate([node(1, 5), node(5, 8), node(6, 9)], within: 1, 10) == [node(1, 5), node(6, 9)])
    }

    @Test func rangesLeavingTheirParentAreDroppedWithTheirChildren() {
        let parent = node(3, 6, [node(4, 5), node(5, 9, [node(6, 7)]), node(2, 4)])
        #expect(PseudoRanges.validate([parent], within: 1, 10) == [node(3, 6, [node(4, 5)])])
    }

    @Test func indentationFallbackNestsBlocksAndKeepsTheClosingBracket() {
        let src = lines("""
        fn a() {
            if x {
                y();
            }
            z();
        }
        let b = 1;
        """)
        let t = PseudoRanges.indentation(src, summary: "file")
        #expect(t.summary == "file")
        #expect(t.nodes == [PseudoNode(start: 1, end: 6, summary: "fn a() {", children: [
            PseudoNode(start: 2, end: 4, summary: "if x {"),
        ])])
    }
}

struct SyntaxTests {
    private func java() throws -> String { try fixture("PaymentService", "java") }

    @Test func languagesByExtension() {
        #expect(Syntax.language(for: "src/lib.rs") == "Rust")
        #expect(Syntax.language(for: "A.java") == "Java")
        #expect(Syntax.language(for: "notes.md") == nil)
        #expect(Syntax.snap([node(1, 2)], text: "x", path: "notes.md") == nil)
    }

    @Test func answersAreKeptPerPathUntilTheTextChanges() {
        // A path of its own, so no other test has asked about it.
        let path = "memo-\(UUID().uuidString).rs", text = "fn a() {}\n"
        #expect(Syntax.cachedHighlights(text, path: path) == nil)
        #expect(Syntax.cachedItems(text, path: path) == nil)
        let highlights = Syntax.highlights(text, path: path), items = Syntax.items(text, path: path)
        #expect(!highlights.isEmpty)
        #expect(Syntax.cachedHighlights(text, path: path) == highlights)
        #expect(Syntax.cachedItems(text, path: path) == items)
        #expect(Syntax.cachedHighlights("fn b() {}\n", path: path) == nil)
        #expect(Syntax.outline("fn b() {}\n", path: path).map(\.name) == ["b"])
    }

    @Test func snapWidensARangeThatCutsAMethodInHalf() throws {
        // 29..40 ends mid-way through `pay` and starts inside the constructor (27..31).
        let out = try #require(Syntax.snap([node(29, 40)], text: try java(), path: "PaymentService.java"))
        #expect(out[0].start == 27)
        #expect(out[0].end > 40)
        // The snapped range now ends where the method does: a closing brace.
        #expect(lines(try java())[out[0].end - 1].trimmingCharacters(in: .whitespaces) == "}")
    }

    @Test func snapKeepsARangeThatAlreadyFitsASyntaxNode() throws {
        let fits = node(27, 31)
        #expect(Syntax.snap([fits], text: try java(), path: "PaymentService.java") == [fits])
    }

    @Test func snapTreatsANodeStartingOnTheFirstLineAsAContainer() throws {
        // Range 2..4 starts on the `mod` line and ends inside it: without the container rule it would grow to the whole module (1..18).
        let rs = try fixture("pseudo", "rs")
        #expect(Syntax.snap([node(2, 4)], text: rs, path: "pseudo.rs") == [node(2, 4)])
        let java = "class A {\n    int x;\n    void f() {\n        x = 1;\n    }\n}\n"
        #expect(Syntax.snap([node(1, 2)], text: java, path: "A.java") == [node(1, 2)])
        // A range that ends on `f`'s header but starts above it cuts `f` in half, so it widens to the whole method.
        #expect(Syntax.snap([node(2, 3)], text: java, path: "A.java") == [node(2, 5)])
    }

    @Test func snapKeepsAnAnnotatedClassHeaderRangeInsideTheClass() throws {
        // `@RestController` is on line 18, `class` on 19: the class body starts a line after the range does.
        let fits = node(18, 31, [node(21, 25), node(27, 31)])
        #expect(Syntax.snap([fits], text: try java(), path: "PaymentService.java") == [fits])
    }

    @Test func snapWorksOnRustAndSnapsChildren() throws {
        let src = try fixture("pseudo", "rs")
        let out = try #require(Syntax.snap([node(5, 9, [node(6, 7)])], text: src, path: "pseudo.rs"))
        #expect(out[0].start == 5)
        #expect(out[0].end == 17)       // the whole `fn`, 5..17
        #expect(out[0].children[0].end >= 7)
    }

    @Test func highlightsMapCapturesToTokenKinds() throws {
        let src = "fn main() { let s = \"é😀\"; // hi\n}"
        let hs = Syntax.highlights(src, path: "main.rs")
        func kinds(_ text: String) -> [Syntax.TokenKind] {
            let ns = src as NSString
            return hs.filter { ns.substring(with: $0.range) == text }.map(\.kind)
        }
        #expect(kinds("fn") == [.keyword])
        #expect(kinds("main") == [.function])
        #expect(kinds("\"é😀\"") == [.string])      // ranges are UTF-16, so the emoji doesn't shift anything after it
        #expect(kinds("// hi") == [.comment])
        let j = try java()
        let jh = Syntax.highlights(j, path: "PaymentService.java")
        let jns = j as NSString
        #expect(jh.contains { jns.substring(with: $0.range) == "class" && $0.kind == .keyword })
        #expect(jh.contains { jns.substring(with: $0.range) == "PaymentRepository" && $0.kind == .type })
        #expect(Syntax.highlights("x", path: "a.txt").isEmpty)
    }

    @Test func captureNamesMapToKinds() {
        #expect(Syntax.kind(of: "function.macro") == .macro)
        #expect(Syntax.kind(of: "function.method") == .function)
        #expect(Syntax.kind(of: "type.builtin") == .type)
        #expect(Syntax.kind(of: "label") == .lifetime)
        #expect(Syntax.kind(of: "punctuation.bracket") == nil)
    }
}

struct LSPFrameTests {
    @Test func encodeCountsBytesNotCharacters() {
        let body = Data("{\"s\":\"é😀\"}".utf8)
        let framed = LSPFrame.encode(body)
        #expect(String(decoding: framed.prefix(upTo: framed.range(of: body)!.lowerBound), as: UTF8.self) == "Content-Length: \(body.count)\r\n\r\n")
        #expect(body.count > "{\"s\":\"é😀\"}".count)
    }

    @Test func decodeRoundTripsOneMessage() {
        var d = LSPFrame.Decoder()
        let body = Data("{\"id\":1}".utf8)
        #expect(d.feed(LSPFrame.encode(body)) == [body])
    }

    @Test func messageSplitAcrossTwoReadsArrivesOnceComplete() {
        var d = LSPFrame.Decoder()
        let body = Data("{\"method\":\"é\"}".utf8)
        let framed = LSPFrame.encode(body)
        let cut = framed.count - 4
        #expect(d.feed(framed.prefix(cut)).isEmpty)
        #expect(d.feed(framed.suffix(from: cut)) == [body])
    }

    @Test func headerSplitAcrossReadsStillDecodes() {
        var d = LSPFrame.Decoder()
        let body = Data("{}".utf8)
        let framed = LSPFrame.encode(body)
        #expect(d.feed(framed.prefix(10)).isEmpty)
        #expect(d.feed(framed.suffix(from: 10)) == [body])
    }

    @Test func oneReadWithTwoMessagesAndTheStartOfAThird() {
        var d = LSPFrame.Decoder()
        let a = Data("{\"a\":1}".utf8), b = Data("{\"b\":2}".utf8), c = Data("{\"c\":3}".utf8)
        let third = LSPFrame.encode(c)
        #expect(d.feed(LSPFrame.encode(a) + LSPFrame.encode(b) + third.prefix(5)) == [a, b])
        #expect(d.feed(third.suffix(from: 5)) == [c])
    }

    @Test func extraHeadersAreIgnoredAndAHeaderWithoutLengthIsDropped() {
        var d = LSPFrame.Decoder()
        let body = Data("{}".utf8)
        let raw = Data("Content-Type: application/vscode-jsonrpc; charset=utf-8\r\ncontent-length: 2\r\n\r\n".utf8) + body
        #expect(d.feed(raw) == [body])
        #expect(d.feed(Data("Foo: bar\r\n\r\n{}".utf8)).isEmpty)
        #expect(d.feed(LSPFrame.encode(body)) == [body])   // and the decoder recovers
    }
}

struct DoneWhenTests {
    let test = """
    #[cfg(test)]
    mod tests {
        #[test]
        fn visible() {
            let folds = parse("x");
            assert_eq!(folds.len(), 1, "one fold");
            assert_eq!(
                folds[0].zoom,
                0,
                "zero zoom"
            );
            assert!(folds.is_empty());
        }

        #[test]
        fn other() {
            assert!(false, "not mine");
        }
    }
    """

    @Test func assertsOfTheNamedFunctionWithTheirMessages() {
        let a = DoneWhen.asserts(in: test, test: "visible")
        #expect(a.map(\.label) == ["one fold", "zero zoom", "assert!(folds.is_empty());"])
        #expect(a.map(\.line) == [6, 7, 12])
        #expect(DoneWhen.asserts(in: test, test: "other").map(\.label) == ["not mine"])
        #expect(DoneWhen.asserts(in: test, test: "missing").isEmpty)
    }

    @Test func realTestFileFixture() throws {
        let a = DoneWhen.asserts(in: try fixture("pseudo", "rs"), test: "pseudo_json_reads_into_folds")
        #expect(a.map(\.label) == [
            "wishlang sent 22 folds for PaymentService.java",
            "the class fold spans the whole class and shows at zoom 0",
            "class PaymentService: …",
        ])
        #expect(a.map(\.line) == [9, 11, 16])
    }

    @Test func panicLineIsReadFromTheOutput() {
        let out = "thread 'tests::visible' panicked at src/pseudo.rs:7:9:\nassertion failed"
        #expect(DoneWhen.panicLine(in: out, testFile: "src/pseudo.rs") == 7)
        #expect(DoneWhen.panicLine(in: out, testFile: "src/other.rs") == nil)
    }

    private func states(_ run: (ok: Bool, output: String)?) -> [DoneWhen.State] {
        DoneWhen.items(source: test, test: "visible", testFile: "src/pseudo.rs", run: run).map(\.state)
    }

    @Test func everythingIsUnknownBeforeARun() {
        #expect(states(nil) == [.unknown, .unknown, .unknown, .unknown])
        #expect(DoneWhen.State.unknown.mark == "○")
    }

    @Test func assertsBeforeThePanicPassItFailsAndLaterOnesStayUnknown() {
        let out = "thread 'visible' panicked at src/pseudo.rs:7:13:\nassertion `left == right` failed"
        #expect(states((false, out)) == [.pass, .pass, .fail, .unknown])
        #expect(states((false, out.replacingOccurrences(of: ":7:", with: ":6:"))) == [.pass, .fail, .unknown, .unknown])
        #expect(DoneWhen.State.pass.mark == "✓" && DoneWhen.State.fail.mark == "✕")
    }

    @Test func aBuildErrorFailsCompilesAndLeavesTheAssertsUnknown() {
        #expect(states((false, "error[E0425]: cannot find value `x`")) == [.fail, .unknown, .unknown, .unknown])
    }

    @Test func aGreenRunPassesEverything() {
        #expect(states((true, "test result: ok")) == [.pass, .pass, .pass, .pass])
    }

    @Test func aRedRunWithoutAPanicLineLeavesAssertsUnknown() {
        #expect(states((false, "exit 1")) == [.pass, .unknown, .unknown, .unknown])
    }
}
