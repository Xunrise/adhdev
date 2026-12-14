import Foundation
import Testing
@testable import ADHDevCore

/// Replies captured from rust-analyzer on this repo (`recent()` in `tickets.rs`, `add_with()` in `pieces.rs`), with their
/// URIs rewritten to `file:///repo/`, and the files they point into (cut down, their line numbers kept).
private func reply(_ name: String) throws -> Any? {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/lanes"))
    return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
}

private let root = "file:///repo/"

/// `backend/src/x.rs` is the fixture `src/x.rs`; any other path is unreadable.
private func lines(_ path: String) -> [String] {
    let name = (path as NSString).lastPathComponent
    guard path == "backend/src/" + name, let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/lanes/src"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.components(separatedBy: "\n")
}

private func built(_ symbol: String) throws -> Lanes.Result {
    Lanes.build(incoming: LSP.incomingCalls(try reply(symbol + "-incoming")), outgoing: LSP.outgoingCalls(try reply(symbol + "-outgoing")),
                references: LSP.locations(try reply(symbol + "-references")), lines: lines, root: root)
}

private func pos(_ l: Int, _ c: Int) -> LSP.Position { .init(line: l, character: c) }
private func span(_ l1: Int, _ l2: Int = -1) -> LSP.Span { .init(start: pos(l1, 0), end: pos(l2 < 0 ? l1 : l2, 0)) }

struct LanesBuildTests {
    @Test func recentHasItsTestTheRegistryCallerAndOnlyExternals() throws {
        let item = try #require(LSP.callItems(try reply("recent-prepare")).first)
        #expect((item.name, item.selectionRange.start) == ("recent", pos(133, 7)))
        let r = try built("recent")
        // The call hierarchy finds the test only; the `ticket.recent` closure comes from the references.
        #expect(r.cards.map(\.lane) == [.tests, .callers])
        let test = r.cards[0], caller = r.cards[1]
        #expect((test.name, test.relation, test.path) == ("recent_orders_open_tickets_by_their_latest_activity", "calls it directly", "backend/src/tickets.rs"))
        #expect(test.site == pos(442, 7) && test.target == pos(442, 7) && test.mark == nil)
        #expect(test.preview == 442..<446)
        #expect((caller.name, caller.relation, caller.path) == ("ticket.recent", "refers to it", "backend/src/tools.rs"))
        #expect(caller.site == pos(157, 45) && caller.target == nil && caller.mark == 157 && caller.preview == 156..<159)
        #expect(caller.context.hasPrefix("backend/src/tools.rs\n") && caller.context.contains("tickets::recent(&c.db()?, limit)"))
        // Everything `recent` calls is rusqlite or std.
        #expect(!r.externals.isEmpty && r.externals.contains("prepare") && !r.cards.contains { $0.lane == .uses })
        // Its test is a leaf in the callers, so nothing is left to follow.
        #expect(r.frontier.isEmpty)
    }

    @Test func addWithHasItsCallerItsUsesAndItsTests() throws {
        let r = try built("add_with")
        let callers = r.cards.filter { $0.lane == .callers }, tests = r.cards.filter { $0.lane == .tests }, uses = r.cards.filter { $0.lane == .uses }
        #expect(callers.map(\.name) == ["add"] && callers[0].relation == "calls it" && callers[0].site == pos(31, 4))
        #expect(callers[0].mark == 31 && callers[0].preview == 30..<33 && callers[0].target == pos(30, 7))
        #expect(r.frontier.map(\.name) == ["add"])
        #expect(tests.count == 6 && tests.allSatisfy { $0.relation == "calls it directly" })
        #expect(tests.map(\.name).contains("add_stores_the_piece_with_the_summary_and_sends_the_lines_to_claude"))
        // Its own functions are cards, in the order the server gave them, once each; the rest is std and rusqlite.
        #expect(uses.map(\.name).contains("str_arg") && uses.map(\.name).contains("summarise") && Set(uses.map(\.name)).count == uses.count)
        #expect(uses.allSatisfy { $0.path.hasPrefix("backend/src/") && $0.mark == nil })
        #expect(!r.externals.isEmpty && r.externals.allSatisfy { n in !uses.contains { $0.name == n } })
        // A reference the hierarchy already gave is not a second card.
        #expect(Set(r.cards.map(\.id)).count == r.cards.count)
        #expect(r.cards.count == 1 + 6 + uses.count)
    }

    @Test func aUseShowsItsFirstLinesAndWhatItsRepeatedCallsAreCalled() throws {
        let call = LSP.Call(item: .init(name: "file", uri: root + "backend/src/pieces.rs", range: span(24, 29), selectionRange: .init(start: pos(26, 3), end: pos(26, 7)), detail: "fn file()", raw: Data()),
                            sites: [span(1), span(2)])
        let r = Lanes.build(incoming: [], outgoing: [call, call], references: [], lines: lines, root: root)
        #expect(r.cards.count == 1, "one card for a name")
        #expect(r.cards[0].relation == "called ×2" && r.cards[0].preview == 26..<30 && r.cards[0].site == pos(26, 3))
        #expect(r.cards[0].context.hasPrefix("backend/src/pieces.rs — fn file()\n"))
    }

    @Test func aFileThatCannotBeReadStillGivesACard() {
        let call = LSP.Call(item: .init(name: "x", uri: root + "gone.rs", range: span(0, 3), selectionRange: span(0), detail: nil, raw: Data()), sites: [span(1)])
        let r = Lanes.build(incoming: [call], outgoing: [], references: [], lines: lines, root: root)
        #expect(r.cards.count == 1 && r.cards[0].preview.isEmpty && r.cards[0].lane == .callers)
    }

    @Test func testsThatReachItThroughCallersGetTheirHop() throws {
        // The calls into `add_with`, taken as the calls into the caller `add`: its non-test caller is the next hop.
        let into = LSP.incomingCalls(try reply("add_with-incoming"))
        let known: Set = ["add_stores_the_piece_with_the_summary_and_sends_the_lines_to_claude"]
        let first = Lanes.hop(incoming: into, via: "add", hop: 1, known: known, lines: lines, root: root)
        #expect(first.tests.count == 5 && first.tests.allSatisfy { $0.relation == "via add()" } && !first.tests.map(\.name).contains(known.first!))
        #expect(first.next.map(\.name) == ["add"])
        let second = Lanes.hop(incoming: into, via: "add", hop: 2, known: [], lines: lines, root: root)
        #expect(second.tests.first?.relation == "via add() +1")
    }

    @Test func relationsAreWorded() {
        typealias R = Lanes.Relation
        #expect([R.callsIt(1), R.callsIt(2), R.called(1), R.called(3)] == ["calls it", "calls it ×2", "called", "called ×3"])
        #expect([R.via("x", hop: 1), R.via("x", hop: 2), R.via("x", hop: 3)] == ["via x()", "via x() +1", "via x() +2"])
    }

    @Test func uriPathsAreInsideTheRoot() {
        #expect(Lanes.path(ofURI: root + "a/b%20c.rs", root: root) == "a/b c.rs")
        #expect(Lanes.path(ofURI: "file:///home/dev/.cargo/x.rs", root: root) == nil)
    }
}

struct LanesRulesTests {
    private func test(_ path: String, _ name: String, _ text: [String], at line: Int = 0) -> Bool {
        Lanes.isTest(path: path, name: name, lines: text, range: span(line), selection: span(line + (text.count > 1 ? 1 : 0)))
    }

    @Test func rustTestsHaveAnAttributeANameOrATestsFolder() {
        #expect(test("src/a.rs", "adds", ["    #[test]", "    fn adds() {}"]))
        #expect(test("src/a.rs", "adds", ["#[tokio::test]", "async fn adds() {}"]))
        #expect(test("src/a.rs", "test_adds", ["fn test_adds() {}"]))
        #expect(test("tests/api.rs", "helper", ["fn helper() {}"]))
        #expect(!test("src/a.rs", "adds", ["fn adds() {}"]))
        #expect(Lanes.isInTestModule(path: "src/a.rs", line: 3, lines: ["fn a() {}", "#[cfg(test)]", "mod tests {", "  fn b() {}"]))
        #expect(!Lanes.isInTestModule(path: "src/a.rs", line: 1, lines: ["fn a() {}", "#[cfg(test)]"]), "the line itself is above nothing")
    }

    @Test func javaAndSwiftHaveTheirOwnMarkers() {
        #expect(test("src/main/Pay.java", "pays", ["  @Test", "  void pays() {}"]))
        #expect(test("src/test/java/Pay.java", "helper", ["void helper() {}"]))
        #expect(test("Pay/PayTest.java", "helper", ["void helper() {}"]))
        #expect(!test("src/main/Pay.java", "pays", ["void pays() {}"]))
        #expect(test("Tests/PayTests.swift", "helper", ["func helper() {}"]))
        #expect(test("Sources/Pay.swift", "pays", ["@Test func pays() {}"]))
        #expect(test("Sources/Pay.swift", "testPays", ["func testPays() {}"]))
        #expect(!test("Sources/Pay.swift", "pays", ["func pays() {}"]))
    }

    @Test func otherLanguagesHaveNoTests() {
        #expect(!test("a.py", "test_x", ["def test_x(): pass"]))
        #expect(!Lanes.isInTestModule(path: "a.py", line: 1, lines: ["#[cfg(test)]", "x"]))
    }

    @Test func ownerIsTheNearestFunctionOrToolNameAbove() {
        let text = ["fn first() {", "    a();", "}", "pub fn second(x: u8) {", "    let y = 1;", "    call();", "}"]
        let o = Lanes.owner(path: "src/a.rs", line: 5, lines: text)
        #expect(o.name == "second" && o.target == pos(3, 7))
        #expect(Lanes.owner(path: "a.swift", line: 1, lines: ["  func go() {", "x"]).target == pos(0, 7))
        let tool = Lanes.owner(path: "src/tools.rs", line: 3, lines: ["    Tool {", "        name: \"ticket.recent\",", "        run: |c| {", "            recent()"])
        #expect(tool.name == "ticket.recent" && tool.target == nil)
        // Nothing within reach: the file.
        let far = Array(repeating: "x", count: 50) + ["use it()"]
        #expect(Lanes.owner(path: "src/a.rs", line: 50, lines: far).name == "a.rs")
        #expect(Lanes.owner(path: "src/a.rs", line: 4, lines: []).name == "a.rs")
        #expect(Lanes.owner(path: "src/a.rs", line: 0, lines: ["define_fn x"]).name == "a.rs", "`fn` inside a word is no function")
    }

    @Test func theFixturesOwnerIsTheRegistryTool() throws {
        let o = Lanes.owner(path: "backend/src/tools.rs", line: 157, lines: lines("backend/src/tools.rs"))
        #expect(o.name == "ticket.recent" && o.target == nil)
    }
}

struct LSPCallsTests {
    @Test func theCallItemsKeepWhatTheServerNeedsBack() throws {
        let item = try #require(LSP.callItems(try reply("add_with-prepare")).first)
        #expect(item.name == "add_with" && item.uri == "file:///repo/backend/src/pieces.rs" && item.selectionRange.start == pos(35, 3))
        #expect((item.request as? [String: Any])?["name"] as? String == "add_with")
        #expect(LSP.callItems(nil).isEmpty && LSP.incomingCalls("x").isEmpty && LSP.callItems([["name": "x"]]).isEmpty)
    }

    @Test func callsCarryTheirSites() throws {
        let into = LSP.incomingCalls(try reply("add_with-incoming"))
        #expect(into.count == 7 && into[0].item.name == "add" && into[0].sites == [.init(start: pos(31, 4), end: pos(31, 12))])
        let out = LSP.outgoingCalls(try reply("add_with-outgoing"))
        #expect(out.contains { $0.item.name == "prepare" || $0.item.uri.hasPrefix("file:///home/dev/") })
        #expect(out.contains { $0.item.name == "str_arg" })
    }

    @Test func theEnclosingFunctionIsTheInnermostOneRoundALine() throws {
        let tree = try reply("documentSymbol-pieces.rs")
        let add = LSP.enclosingFunction(line: 31, in: tree)
        #expect(add?.name == "add" && add?.at == pos(30, 7))
        #expect(LSP.enclosingFunction(line: 130, in: tree)?.name == "add_stores_the_piece_with_the_summary_and_sends_the_lines_to_claude", "a test inside the `tests` module")
        #expect(LSP.enclosingFunction(line: 10, in: tree) == nil, "a constant is no function")
        #expect(LSP.enclosingFunction(line: 0, in: nil) == nil)
    }
}

struct LanesCursorTests {
    private func card(_ id: String, _ lane: Lanes.Lane) -> Lanes.Card {
        .init(id: id, lane: lane, name: id, relation: "", path: "", site: pos(0, 0), target: nil, preview: 0..<0, mark: nil, context: "")
    }
    /// Given out of order: the walk is callers, uses, tests.
    private let cards: [Lanes.Card] = [.init(id: "t1", lane: .tests, name: "", relation: "", path: "", site: pos(0, 0), target: nil, preview: 0..<0, mark: nil, context: ""),
                                       .init(id: "u1", lane: .uses, name: "", relation: "", path: "", site: pos(0, 0), target: nil, preview: 0..<0, mark: nil, context: ""),
                                       .init(id: "c1", lane: .callers, name: "", relation: "", path: "", site: pos(0, 0), target: nil, preview: 0..<0, mark: nil, context: ""),
                                       .init(id: "c2", lane: .callers, name: "", relation: "", path: "", site: pos(0, 0), target: nil, preview: 0..<0, mark: nil, context: "")]

    @Test func startsOnTheFirstCallerElseTheFirstCard() {
        var c = Lanes.Cursor()
        c.start(cards)
        #expect(c.selected == "c1")
        c.start(cards.filter { $0.lane != .callers })
        #expect(c.selected == "u1")
        c.start([])
        #expect(c.selected == nil)
    }

    @Test func jAndKWalkTheOrderAndStopAtTheEnds() {
        var c = Lanes.Cursor(selected: "c2")
        c.move(.next, in: cards)
        #expect(c.selected == "u1", "past the callers is the uses")
        c.move(.next, in: cards); c.move(.next, in: cards)
        #expect(c.selected == "t1", "and stops at the last")
        c.move(.previous, in: cards); c.move(.previous, in: cards); c.move(.previous, in: cards); c.move(.previous, in: cards)
        #expect(c.selected == "c1", "and at the first")
    }

    @Test func hAndLMoveBetweenLanesAndStopAtTheEdges() {
        var c = Lanes.Cursor(selected: "c2")
        c.move(.lane, in: cards)
        #expect(c.selected == "u1")
        c.move(.lane, in: cards)
        #expect(c.selected == "t1")
        c.move(.lane, in: cards)
        #expect(c.selected == "t1", "no lane after the tests")
        c.move(.laneBack, in: cards)
        #expect(c.selected == "u1")
        c.move(.laneBack, in: cards); c.move(.laneBack, in: cards)
        #expect(c.selected == "c1", "no lane before the callers: the first card")
        // An empty lane in between is passed over to the end, or the start.
        var d = Lanes.Cursor(selected: "c1")
        d.move(.lane, in: cards.filter { $0.lane != .uses })
        #expect(d.selected == "t1")
    }

    @Test func aSelectionThatIsGoneCountsAsTheFirstAndNoCardsMoveNothing() {
        var c = Lanes.Cursor(selected: "gone")
        c.move(.next, in: cards)
        #expect(c.selected == "c2")
        var e = Lanes.Cursor()
        e.move(.next, in: [])
        #expect(e.selected == nil)
    }

    @Test func theTrailPushesAndPopsLastFirst() {
        var c = Lanes.Cursor(selected: "c1")
        let a = Lanes.Step(name: "add_with", path: "p.rs", position: pos(35, 7)), b = Lanes.Step(name: "add", path: "p.rs", position: pos(30, 7))
        c.push(a); c.push(b)
        #expect(c.trail == [a, b])
        c.clearSelection()
        #expect(c.selected == nil && c.trail.count == 2, "re-centring keeps the trail")
        #expect(c.pop() == b && c.pop() == a && c.pop() == nil)
        c.push(a); c.reset()
        #expect(c.trail.isEmpty && c.selected == nil)
    }
}
