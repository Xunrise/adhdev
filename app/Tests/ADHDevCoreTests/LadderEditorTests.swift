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
