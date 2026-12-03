import Testing
@testable import ADHDevCore

@Suite struct TicketBoardTests {
    func row(_ k: String, _ s: String, p: Int = 3, c: String? = nil, r: Double = 0, u: String = "") -> TicketRow {
        TicketRow(key: k, status: s, priority: p, cluster: c, rank: r, updated: u)
    }

    @Test func columnsFollowTheStatusOrder() {
        #expect(TicketBoard.columns([]).map(\.status) == TicketDetail.statuses)
    }

    @Test func todoGroupsByClusterWithLooseLastAndSortsByPriorityThenRank() {
        let cols = TicketBoard.columns([
            row("A", "todo", p: 3, c: "zeta"), row("B", "todo", p: 1), row("C", "todo", p: 2, c: "alpha", r: 2),
            row("D", "todo", p: 2, c: "alpha", r: 1), row("E", "todo", p: 1, c: "alpha"),
        ])
        let todo = cols[1]
        #expect(todo.groups.map(\.cluster) == ["alpha", "zeta", nil])
        #expect(todo.groups[0].rows.map(\.key) == ["E", "D", "C"])
        #expect(todo.count == 5)
    }

    @Test func doingIsOneGroupAndDoneIsNewestFirst() {
        let cols = TicketBoard.columns([
            row("A", "doing", p: 2, c: "x"), row("B", "doing", p: 1),
            row("C", "done", u: "2026-01-01"), row("D", "done", u: "2026-02-01"),
        ])
        #expect(cols[2].groups.count == 1 && cols[2].rows.map(\.key) == ["B", "A"])
        #expect(cols[3].rows.map(\.key) == ["D", "C"])
        #expect(cols[4].count == 0 && cols[4].groups.isEmpty)
    }

    @Test func listSectionsOpenFirstThenCollapsible() {
        let s = TicketBoard.listSections([row("A", "done"), row("B", "doing")])
        #expect(s.map(\.status) == ["doing", "todo", "backlog", "done", "canceled"])
        #expect(s.map(\.collapsible) == [false, false, false, true, true])
        #expect(s[0].rows.map(\.key) == ["B"])
    }

    @Test func movingCarriesTheSelectionOnlyWhenTheDraggedCardIsInIt() {
        #expect(TicketBoard.moving(dragged: "A", selection: ["A", "B"]) == ["A", "B"])
        #expect(TicketBoard.moving(dragged: "C", selection: ["A", "B"]) == ["C"])
        #expect(TicketBoard.moving(dragged: "C", selection: []) == ["C"])
    }
}
