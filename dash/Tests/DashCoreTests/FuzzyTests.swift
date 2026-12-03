import Foundation
import Testing
@testable import DashCore

struct FuzzyTests {
    @Test func matchesSubsequencesIgnoringCaseAndDiacritics() {
        #expect(Fuzzy.score("hrv", "Book September in Harvest") != nil)
        #expect(Fuzzy.score("CAFE", "café order") != nil)
        #expect(Fuzzy.score("xyz", "Harvest") == nil)
        #expect(Fuzzy.score("tsevrah", "harvest") == nil, "order matters")
        #expect(Fuzzy.score("", "anything") == 0)
    }

    @Test func prefersWordStartsAndRuns() throws {
        let start = try #require(Fuzzy.score("har", "Harvest"))
        let inside = try #require(Fuzzy.score("har", "Sharp"))
        #expect(start > inside)
        #expect(Fuzzy.score("har", "xhxxaxxr") == nil, "letters scattered mid-word are not a match")
        #expect(Fuzzy.score("fact", "Book all of September (and keep October current)") == nil)
        #expect(Fuzzy.score("fact", "Set up the Factory") != nil)
        #expect(Fuzzy.score("hrv", "Book September in Harvest Report View") != nil, "word starts still match")
    }

    @Test func everyTokenMustMatchSomeField() {
        #expect(Fuzzy.score("harvest psa", fields: ["Book Harvest", "PSA · Offer"]) != nil)
        #expect(Fuzzy.score("harvest zzz", fields: ["Book Harvest", "PSA · Offer"]) == nil)
    }

    @Test func rankKeepsOrderOnTiesAndDropsMisses() {
        let items = ["alpha", "beta", "alphabet", "gamma"]
        #expect(Fuzzy.rank("", items) { [$0] } == items)
        #expect(Fuzzy.rank("alp", items) { [$0] } == ["alpha", "alphabet"])
        #expect(Fuzzy.rank("bet", items) { [$0] }.first == "beta")
    }
}

struct PickerTests {
    private func board() throws -> Board { try Board.decoder.decode(Board.self, from: fixture("board-sample")) }

    @Test func corpusHoldsScreensFightsOpenTasksClientsAndDays() throws {
        let b = try board()
        let items = Picker.items(board: b, now: Lists.now(b), activeDays: ["2026-12-01"], fights: [(id: 7, title: "Boss")])
        #expect(items.first?.target == .screen("home"))
        #expect(items.contains { $0.target == .fight(7) })
        #expect(items.contains { $0.target == .client("PSA") })
        #expect(items.contains { $0.target == .day("2026-12-01") })
        #expect(!items.contains { $0.target == .task("secretary:n4") }, "done items are left out")
        let tasks = items.filter { $0.kind == .task }.map(\.target)
        #expect(tasks.count == Set(tasks).count, "Now items are not listed twice")
        #expect(tasks.prefix(Lists.now(b).flatMap(\.entries).count) == Lists.now(b).flatMap(\.entries).map { .task($0.item.ref) }[...])
    }

    @Test func rankFindsTasksByTicketKeyAndClient() throws {
        let b = try board()
        let items = Picker.items(board: b, now: Lists.now(b), activeDays: [], fights: [])
        #expect(Picker.rank("R-2", items).first?.target == .task("cockpit:R-2"))
        #expect(Picker.rank("workshop", items).first?.target == .task("secretary:n2"))
        #expect(Picker.rank("sett", items).first?.target == .screen("settings"))
    }
}
