import Foundation
import Testing
@testable import DashCore

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

struct ModelsTests {
    @Test func decodesTheBoardSample() throws {
        let b = try Board.decoder.decode(Board.self, from: fixture("board-sample"))
        #expect(b.today == "2026-12-02")
        #expect(b.rev == "cc93db0028fc9235")
        #expect(b.accounts.map(\.name) == ["PSA", "SQUER", "Internal", "Unassigned"])
        #expect(b.accounts[0].color == "#2f80ed" && b.accounts[1].color == nil)
        #expect(b.accounts[0].counts == Counts(open: 2, overdue: 1, waiting: 1, done: 1))
        let offer = b.accounts[0].projects[1].items
        #expect(offer[0].overdue && offer[0].status == .todo)
        #expect(offer[1].ticket == "TIC-1" && offer[1].dueThisWeek)
        #expect(offer[2].status == .waiting)
        #expect(b.accounts[0].projects[0].items[0].isDone)
        #expect(b.accounts[0].projects[0].items[0].doneAt == "2026-12-02T10:00:00.000Z")
        #expect(b.accounts[1].projects[0].items[0].priority == 3)
        #expect(b.stats == Stats(xp: 45, level: 1, xpInto: 45, xpNext: 100, streak: 2, bestStreak: 2, xpToday: 35, doneToday: 1, focusToday: 1))
        #expect(b.stats.levelProgress == 0.45)
        #expect(b.days.map(\.day) == ["2026-12-01", "2026-12-02"])
        #expect(b.log.count == 3 && b.log[0].ref == "cockpit:OLD-1")
    }

    @Test func formatting() {
        #expect(Formatting.mmss(125) == "02:05")
        #expect(Formatting.mmss(-4) == "00:00")
        #expect(Formatting.timestamp("2026-12-02T10:00:00.000Z") == Formatting.timestamp("2026-12-02T10:00:00Z"))
        #expect(Formatting.timestamp("nope") == nil)
        let cal = Calendar(identifier: .gregorian)
        #expect(Formatting.day("2026-12-02", calendar: cal).map { cal.component(.day, from: $0) } == 2)
    }
}
