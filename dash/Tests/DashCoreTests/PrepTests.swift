import Foundation
import Testing
@testable import DashCore

struct PrepTests {
    private func board() throws -> Board { try Board.decoder.decode(Board.self, from: fixture("board-sample")) }
    private func groups(_ q: String = "", account: String? = nil, late: Bool = false, excluding: Set<String> = []) throws -> [PrepPick.Group] {
        PrepPick.groups(board: try board(), query: q, account: account, lateOnly: late, excluding: excluding)
    }
    private func refs(_ g: [PrepPick.Group]) -> [String] { PrepPick.flat(g).map(\.item.ref) }

    @Test func groupsListOpenItemsByAccountAndProject() throws {
        let g = try groups()
        #expect(g.map(\.title) == ["PSA · Offer", "SQUER · Cockpit", "Internal · r", "Unassigned · Misc"])
        #expect(!refs(g).contains("secretary:n4"), "done items are not offered")
    }

    @Test func filtersByQueryAccountLateAndLineup() throws {
        #expect(refs(try groups("workshop")) == ["secretary:n2"])
        #expect(refs(try groups("squer")) == ["cockpit:R-2"], "the account name matches")
        #expect(refs(try groups(account: "PSA")) == ["secretary:n1", "secretary:n2", "secretary:n3"])
        #expect(refs(try groups(late: true)) == ["secretary:n1"])
        #expect(!refs(try groups(excluding: ["R-2", "TIC-1"])).contains("cockpit:R-2"))
        #expect(!refs(try groups(excluding: ["TIC-1"])).contains("secretary:n2"), "a linked item leaves with its ticket")
        #expect(try groups("nothing like this").isEmpty)
    }

    @Test func accountChipsSkipAccountsWithNothingOpen() throws {
        #expect(PrepPick.accounts(board: try board()) == ["PSA", "SQUER", "Internal", "Unassigned"])
    }

    @Test func selectionWalksTheFlatListAndHoldsAtTheEnds() throws {
        let list = PrepPick.flat(try groups())
        let first = list.first!.item.ref, last = list.last!.item.ref
        #expect(PrepPick.move(from: nil, in: list, by: 1) == first)
        #expect(PrepPick.move(from: nil, in: list, by: -1) == last)
        #expect(PrepPick.move(from: first, in: list, by: -1) == first)
        #expect(PrepPick.move(from: last, in: list, by: 1) == last)
        #expect(PrepPick.move(from: first, in: list, by: 1) == list[1].item.ref)
        #expect(PrepPick.move(from: "gone", in: list, by: 1) == first)
        #expect(PrepPick.move(from: nil, in: [], by: 1) == nil)
    }

    @Test func selectionLandsOnTheNeighbourWhenAnItemLeaves() throws {
        let list = PrepPick.flat(try groups())
        #expect(PrepPick.after(removing: list[0].item.ref, in: list) == list[1].item.ref)
        #expect(PrepPick.after(removing: list.last!.item.ref, in: list) == list[list.count - 2].item.ref)
        #expect(PrepPick.after(removing: "x", in: list) == nil)
    }

    @Test func reorderingMovesOneKeyInFrontOfAnother() {
        let k = ["A", "B", "C", "D"]
        #expect(PrepPick.reordered(k, moving: "D", before: "B") == ["A", "D", "B", "C"])
        #expect(PrepPick.reordered(k, moving: "A", before: "D") == ["B", "C", "A", "D"])
        #expect(PrepPick.reordered(k, moving: "A", before: nil) == ["B", "C", "D", "A"])
        #expect(PrepPick.reordered(k, moving: "B", before: "B") == k)
        #expect(PrepPick.reordered(k, moving: "Z", before: "A") == k)
    }

    @Test func startSaysWhatItStartsOrWhyNot() {
        #expect(PrepStart.state(lineup: 3, claude: 2, roundRunning: false, starting: false) == .ready(bosses: 3, claude: 2))
        #expect(PrepStart.state(lineup: 0, claude: 0, roundRunning: false, starting: false) == .disabled(.emptyLineup))
        #expect(PrepStart.state(lineup: 3, claude: 2, roundRunning: true, starting: false) == .disabled(.roundRunning))
        #expect(PrepStart.state(lineup: 3, claude: 2, roundRunning: false, starting: true) == .disabled(.starting))
        #expect(PrepStart.state(lineup: 0, claude: 0, roundRunning: true, starting: false) == .disabled(.roundRunning), "a running round is the first reason")
    }

    @Test func objectivesComeFromTheChecklistLines() {
        let body = "Intro\n- [ ] first\n  - [x] second done\n* [ ] third\n- [ ]\n- plain bullet\n"
        #expect(TicketObjectives.parse(body) == [.init(text: "first", done: false), .init(text: "second done", done: true), .init(text: "third", done: false)])
        #expect(TicketObjectives.parse("no list").isEmpty)
    }

    private func turn(_ reply: String) throws -> Turn {
        let json = ["id": 1, "kind": "user", "started": "t", "prompt": "p", "reply": reply, "tools": []] as [String: Any]
        return try Board.decoder.decode(Turn.self, from: JSONSerialization.data(withJSONObject: json))
    }
    private func closed(_ text: String) throws -> TicketEvent {
        let json = ["id": 2, "kind": "closed", "text": text, "at": "t"] as [String: Any]
        return try Board.decoder.decode(TicketEvent.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func lastSessionIsThreeStrippedLinesAndTheCloseNote() throws {
        let t = try turn("## Done\n\n**Native** input is in.\n\n```swift\nlet x = 1\n```\n- migration missing\nfourth line")
        let s = LastSession.summary(turn: t, events: [try closed("first"), try closed(" shipped it ")])
        #expect(s.reply == "Done Native input is in. migration missing")
        #expect(s.closed == "shipped it")
        #expect(LastSession.summary(turn: nil, events: []).isEmpty)
    }

    @Test func potSizesAreNamedInCozyOnly() {
        #expect([15, 25, 50, 30].map(Wording.cozy.presetCaption) == ["a cup", "a pot", "an afternoon", nil])
        #expect([15, 25, 50].allSatisfy { Wording.neon.presetCaption($0) == nil })
        #expect(Wording.neon.startWill(3, 2, 25) == "starts 3 bosses (2 with Claude) · 25 min")
        #expect(Wording.cozy.startWill(3, 2, 25) == "wakes 2 cats and starts a 25 min pot")
    }
}
