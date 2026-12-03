import Testing
@testable import DashCore

private func item(_ ref: String, _ status: Item.Status, due: String? = nil, overdue: Bool = false) -> Item {
    Item(ref: ref, source: "secretary", title: ref, status: status, due: due, url: nil, doneAt: nil, ticket: nil, priority: nil, overdue: overdue, dueThisWeek: false)
}

struct ProjectsTests {
    @Test func summaryCountsOpenOverdueAndNextDue() {
        let p = Project(name: "SQUER - Factory", items: [
            item("a", .todo, due: "2026-12-01", overdue: true), item("b", .doing, due: "2026-12-09"), item("c", .backlog, due: "2026-12-05"),
            item("d", .waiting, due: "2026-12-04"), item("e", .done, due: "2026-12-04"), item("f", .todo),
        ], settings: ProjectSettings(description: "Platform", palaver: "Factory", notionProject: "n", jql: "project = F"))
        let a = Account(name: "SQUER", color: nil, counts: Counts(open: 0, overdue: 0, waiting: 0, done: 0), projects: [p, Project(name: "Empty", items: [])])
        let rows = ProjectTable.summaries(a, today: "2026-12-03")
        #expect(rows[0] == ProjectSummary(name: "SQUER - Factory", description: "Platform", linked: ["Palaver", "Notion", "Jira"], open: 4, overdue: 1, nextDue: "2026-12-05"))
        #expect(rows[1].open == 0 && rows[1].nextDue == nil && rows[1].linked.isEmpty)
    }

    @Test func jiraModeLinksTheProjectAndTheFilterMatchesNameOrDescription() {
        let acc = AccountSettings(jiraMode: "daemon")
        let a = Account(name: "A", color: nil, counts: Counts(open: 0, overdue: 0, waiting: 0, done: 0),
                        projects: [Project(name: "Billing", items: [], settings: ProjectSettings(description: "invoices")), Project(name: "Offer", items: [])], settings: acc)
        let rows = ProjectTable.summaries(a, today: "2026-12-03")
        #expect(rows.allSatisfy { $0.linked == ["Jira"] })
        #expect(ProjectTable.filter(rows, query: "invo").map(\.name) == ["Billing"])
        #expect(ProjectTable.filter(rows, query: "").count == 2 && ProjectTable.filter(rows, query: "zzz").isEmpty)
    }
}
