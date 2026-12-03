import Foundation
import Testing
@testable import DashCore

private func item(_ ref: String, _ status: String = "todo", due: String? = nil, doneAt: String? = nil, overdue: Bool = false, week: Bool = false) -> Item {
    let json = """
    {"ref":"\(ref)","source":"s","title":"\(ref)","status":"\(status)","due":\(due.map { "\"\($0)\"" } ?? "null"),
     "url":null,"done_at":\(doneAt.map { "\"\($0)\"" } ?? "null"),"ticket":null,"priority":null,"overdue":\(overdue),"due_this_week":\(week)}
    """
    return try! Board.decoder.decode(Item.self, from: Data(json.utf8))
}

private func account(_ projects: [(String, [Item])]) -> Account {
    Account(name: "A", color: nil, counts: Counts(open: 0, overdue: 0, waiting: 0, done: 0), projects: projects.map { Project(name: $0.0, items: $0.1) })
}

struct ListsTests {
    @Test func nowFromTheSample() throws {
        let b = try Board.decoder.decode(Board.self, from: fixture("board-sample"))
        let s = Lists.now(b)
        #expect(s.map(\.title) == ["OVERDUE", "DUE THIS WEEK", "WAITING ON OTHERS"])
        #expect(s.map(\.plain) == ["Overdue", "Due this week", "Waiting on others"])
        #expect(s.map { $0.entries.map(\.item.ref) } == [["secretary:n1"], ["secretary:n2"], ["secretary:n3"]])
        #expect(s[0].entries[0].account == "PSA" && s[0].entries[0].project == "Offer")
    }

    @Test func nowSortsByDueAndDropsEmptySectionsAndDone() {
        let acc = account([("P", [
            item("late-b", due: "2026-12-01", overdue: true),
            item("late-a", due: "2026-11-20", overdue: true),
            item("done", "done", doneAt: "2026-12-02T10:00:00Z", overdue: true),
            item("wait-overdue", "waiting"),
        ])])
        let board = Board(today: "2026-12-02", rev: "x", accounts: [acc], stats: stats, days: [], log: [])
        let s = Lists.now(board)
        #expect(s.map(\.kind) == [.overdue, .waiting])
        #expect(s[0].entries.map(\.item.ref) == ["late-a", "late-b"])
    }

    @Test func clientOrdersOpenThenWaitingThenDoneNewestFirst() {
        let acc = account([
            ("Empty", []),
            ("Work", [
                item("done-old", "done", doneAt: "2026-11-28T10:00:00Z"),
                item("wait", "waiting"),
                item("plain-nodue"),
                item("plain-due", due: "2026-12-05"),
                item("late", due: "2026-12-01", overdue: true),
                item("done-new", "done", doneAt: "2026-12-02T10:00:00Z"),
            ]),
        ])
        let s = Lists.client(acc)
        #expect(s.map(\.title) == ["WORK"])
        #expect(s[0].entries.map(\.item.ref) == ["late", "plain-due", "plain-nodue", "wait", "done-new", "done-old"])
    }

    @Test func clientFromTheSample() throws {
        let b = try Board.decoder.decode(Board.self, from: fixture("board-sample"))
        let psa = Lists.client(b.accounts[0])
        #expect(psa.map(\.title) == ["BILLING", "OFFER"])
        #expect(psa[1].entries.map(\.item.ref) == ["secretary:n1", "secretary:n2", "secretary:n3"])
    }

    @Test func ticketsKeepTheDaemonOrderOnTies() {
        let acc = account([("P", [item("b"), item("a"), item("c")])])
        #expect(Lists.client(acc)[0].entries.map(\.item.ref) == ["b", "a", "c"])
    }

    private var stats: Stats { Stats(xp: 0, level: 1, xpInto: 0, xpNext: 100, streak: 0, bestStreak: 0, xpToday: 0, doneToday: 0, focusToday: 0) }
}

struct TolerantDecodingTests {
    @Test func unknownStatusDecodesAsOther() throws {
        var s = String(decoding: try fixture("board-sample"), as: UTF8.self)
        s = s.replacingOccurrences(of: "\"status\": \"waiting\"", with: "\"status\": \"paused\"")
        let b = try Board.decoder.decode(Board.self, from: Data(s.utf8))
        let it = b.accounts[0].projects[1].items[2]
        #expect(it.status == .other("paused"))
        #expect(!it.isDone)
        #expect(Item.Status("done") == .done)
        let enc = try JSONEncoder().encode([Item.Status.other("paused"), .doing])
        #expect(String(decoding: enc, as: UTF8.self) == "[\"paused\",\"doing\"]")
    }

    @Test func decodesATicketView() throws {
        let json = """
        {"key":"R-1","repo":"r","title":"T","body":"- [ ] a","status":"doing","priority":2,"project":"P","cluster":null,
         "blocked_by":"R-0","session":null,"rank":1.0,"created":"x","updated":"y",
         "links":[{"kind":"waypoint","ref":"c1","title":"Case","path":"https://x","why":"","at":"z"}],
         "sessions":[],"events":[{"id":3,"ticket":"R-1","session":null,"kind":"comment","text":"hi","at":"2026-12-02T10:00:00Z"}]}
        """
        let t = try Board.decoder.decode(TicketDetail.self, from: Data(json.utf8))
        #expect(t.blockedBy == "R-0" && t.links[0].kind == "waypoint" && t.events[0].id == 3)
        #expect(!t.isClosed)
    }
}

struct ListNavTests {
    @Test func movesAndJumps() {
        let l = ["a", "b", "c"]
        #expect(ListNav.apply(.by(10), from: "a", in: l) == "c")
        #expect(ListNav.apply(.by(-10), from: "c", in: l) == "a")
        #expect(ListNav.apply(.first, from: "b", in: l) == "a")
        #expect(ListNav.apply(.last, from: nil, in: l) == "c")
        #expect(ListNav.apply(.last, from: nil, in: []) == nil)
    }
}

struct ListFilterTests {
    private func board() throws -> Board { try Board.decoder.decode(Board.self, from: fixture("board-sample")) }

    @Test func filterKeepsMatchingEntriesAndDropsEmptySections() throws {
        let b = try board()
        let all = Lists.client(try #require(b.accounts.first { $0.name == "PSA" }))
        #expect(Lists.filter(all, query: "") == all)
        let hit = Lists.filter(all, query: "workshop")
        #expect(hit.flatMap(\.entries).map(\.id) == ["secretary:n2"])
        #expect(Lists.filter(all, query: "nothing like this").isEmpty)
    }

    @Test func ticketFilterMatchesKeyAndCluster() {
        let rows = [TicketRow(key: "R-2", status: "todo", priority: 2, cluster: "auth", rank: 0, updated: ""),
                    TicketRow(key: "R-3", status: "todo", priority: 2, cluster: nil, rank: 0, updated: "")]
        #expect(TicketBoard.filter(rows, query: "r-3").map(\.key) == ["R-3"])
        #expect(TicketBoard.filter(rows, query: "auth").map(\.key) == ["R-2"])
        #expect(TicketBoard.filter(rows, query: " ").count == 2)
    }

    @Test func recentMergesOpensWithDaemonActivity() {
        let e = ["cockpit:A", "cockpit:B", "cockpit:C", "cockpit:D", "src:x"]
            .reduce(into: [String: Entry]()) { $0[$1] = Entry(item: item($1, $1 == "cockpit:D" ? "done" : "todo"), account: "A", project: "P") }
        let t = { (s: Double) in Date(timeIntervalSince1970: 1_764_000_000 + s) }
        let opened = ["src:x": t(30), "cockpit:A": t(10), "cockpit:D": t(50), "gone:1": t(60)]
        // B only from the daemon; A opened earlier but touched later; D is done; gone:1 is not on the board.
        let activity = [RecentTicket(key: "A", at: "2025-11-24T16:00:40.000Z"), RecentTicket(key: "B", at: "2025-11-24T16:00:20Z"),
                        RecentTicket(key: "C", at: "not a date")]
        let refs = Lists.recent(entries: e, opened: opened, activity: activity).map(\.item.ref)
        #expect(refs == ["cockpit:A", "src:x", "cockpit:B"])
        #expect(Lists.recent(entries: e, opened: opened, activity: activity, limit: 1).map(\.item.ref) == ["cockpit:A"])
    }
}
