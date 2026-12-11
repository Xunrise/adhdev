import Testing
@testable import ADHDevCore

struct QuickDueTests {
    private func dates(_ today: String) -> [String] { QuickDue.options(today: today).map(\.date) }

    @Test func offersTheSixShortcutsFromTheBoardsToday() {
        #expect(QuickDue.options(today: "2026-12-03").map(\.label) == ["Today", "+1d", "+3d", "Next Monday", "+1w", "+1m"])
        // 2026-12-03 is a Thursday.
        #expect(dates("2026-12-03") == ["2026-12-03", "2026-12-04", "2026-12-06", "2026-12-07", "2026-12-10", "2027-01-03"])
    }

    @Test func nextMondayIsAlwaysAfterToday() {
        #expect(dates("2026-12-07")[3] == "2026-12-14")  // a Monday: a week away
        #expect(dates("2026-12-06")[3] == "2026-12-07")  // a Sunday
        #expect(dates("2026-12-05")[3] == "2026-12-07")  // a Saturday
        #expect(dates("2026-12-28")[3] == "2027-01-04")  // across the year
    }

    @Test func monthEndClampsAndLeapYearsHold() {
        #expect(dates("2026-01-31")[5] == "2026-02-28")
        #expect(dates("2028-01-31")[5] == "2028-02-29")
        #expect(dates("2026-12-31")[5] == "2027-01-31")
    }

    @Test func shiftedStartsFromTheItemsDateOrToday() {
        #expect(QuickDue.shifted("2026-12-05", by: 1, today: "2026-12-03") == "2026-12-06")
        #expect(QuickDue.shifted(nil, by: 7, today: "2026-12-03") == "2026-12-10")
        #expect(QuickDue.options(today: "nope").isEmpty)
    }
}
