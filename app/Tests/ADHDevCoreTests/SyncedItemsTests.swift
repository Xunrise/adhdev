import Testing
@testable import ADHDevCore

private func entry(_ ref: String, _ source: String, _ title: String, ticket: String? = nil, status: Item.Status = .todo, due: String? = nil) -> Entry {
    Entry(item: Item(ref: ref, source: source, title: title, status: status, due: due, url: nil, doneAt: nil, ticket: ticket, priority: nil, overdue: false, dueThisWeek: false),
          account: "", project: "Recents")
}

struct SyncedItemsTests {
    @Test func namesRefs() {
        #expect(SyncedItems.shortKey("jira:ADH-9") == "ADH-9")
        #expect(SyncedItems.shortKey("github:acme/adhdev#63") == "#63")
        #expect(SyncedItems.shortKey("adhd:USE-1") == "USE-1")
        #expect(SyncedItems.shortKey("plain") == "plain")
    }

    @Test func subtitleSaysSourceStatusProjectAndDue() {
        #expect(SyncedItems.subtitle(entry("jira:ADH-9", "jira", "t")) == "Jira · new · Recents")
        #expect(SyncedItems.subtitle(entry("github:o/r#1", "github", "t", status: .doing, due: "2026-12-12")) == "GitHub · in progress · Recents · due 2026-12-12")
    }

    @Test func oneExternalItemOnATicketPointsAtIt() {
        let l = SyncedItems.linked([entry("adhd:USE-3", "adhd", "Migrate once"), entry("jira:ADH-11", "jira", "Daemon restarts", ticket: "USE-3")])
        #expect(l.map(\.label) == ["ADH-11 → USE-3"])
        #expect(l[0].note.contains("USE-3, Migrate once"))
    }

    @Test func aPullRequestAndAJiraItemOnOneTicketPairUp() {
        let l = SyncedItems.linked([
            entry("github:o/r#57", "github", "Keep order", ticket: "USE-1"),
            entry("jira:ADH-9", "jira", "Recents jump", ticket: "USE-1"),
        ])
        #expect(l.map(\.label) == ["#57 ↔ ADH-9"])
    }

    @Test func doneAndUnlinkedItemsAreLeftOut() {
        let l = SyncedItems.linked([entry("jira:A-1", "jira", "x", ticket: "USE-1", status: .done), entry("jira:A-2", "jira", "y"), entry("adhd:USE-1", "adhd", "own", ticket: "USE-1")])
        #expect(l.isEmpty)
    }
}
