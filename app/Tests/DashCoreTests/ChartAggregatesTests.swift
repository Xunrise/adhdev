import Foundation
import Testing
@testable import DashCore

private var cet: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(secondsFromGMT: 3600)!
    c.firstWeekday = 2
    return c
}

/// Today is 2026-12-02 (a Wednesday). The 23:30Z row is already 00:30 on the 2nd in UTC+1.
private func board(log: String, days: String, accounts: String = "[]") throws -> Board {
    let json = """
    {"today":"2026-12-02","rev":"r","accounts":\(accounts),
     "stats":{"xp":0,"level":1,"xp_into":0,"xp_next":100,"streak":1,"best_streak":2,"xp_today":0,"done_today":0,"focus_today":0},
     "days":\(days),"log":\(log)}
    """
    return try Board.decoder.decode(Board.self, from: Data(json.utf8))
}

private let log = """
[{"at":"2026-11-17T10:00:00.000Z","kind":"item","ref":"cockpit:OLD-1","xp":99,"title":"outside the window"},
 {"at":"2026-11-20T10:00:00.000Z","kind":"item","ref":"cockpit:A-1","xp":14,"title":"A"},
 {"at":"2026-12-01T10:00:00.000Z","kind":"item","ref":"cockpit:A-2","xp":14,"title":"B"},
 {"at":"2026-12-01T23:30:00.000Z","kind":"item","ref":"cockpit:A-3","xp":10,"title":"after midnight"},
 {"at":"2026-12-02T08:30:00Z","kind":"item","ref":"cockpit:A-4","xp":10,"title":"first"},
 {"at":"2026-12-02T08:45:10.123Z","kind":"item","ref":"secretary:n1","xp":10,"title":"second"},
 {"at":"2026-12-02T10:00:00.000Z","kind":"focus","ref":"focus:7","xp":25,"title":"cockpit:A-4"}]
"""
private let days = """
[{"day":"2026-11-17","xp":99,"done":1,"focus":0},{"day":"2026-11-20","xp":14,"done":1,"focus":0},
 {"day":"2026-12-01","xp":14,"done":1,"focus":0},{"day":"2026-12-02","xp":55,"done":3,"focus":1}]
"""
private let blocks = [
    FocusBlock(id: 7, ref: "cockpit:A-4", plannedMin: 25, started: "2026-12-02T09:35:00.000Z", ended: "2026-12-02T10:00:00.000Z", xp: 25),
    FocusBlock(id: 8, plannedMin: 25, started: "2026-12-02T10:30:00Z", ended: "2026-12-02T10:40:00Z", outcome: "abandoned"),
    FocusBlock(id: 9, kind: "break", plannedMin: 5, started: "2026-12-02T10:40:00Z", ended: "2026-12-02T10:45:00Z"),
    FocusBlock(id: 5, plannedMin: 25, started: "2026-12-01T09:00:00Z", ended: "2026-12-01T09:25:00Z"),
]

struct ChartAggregatesTests {
    func agg() throws -> ChartAggregates { ChartAggregates(board: try board(log: log, days: days), blocks: blocks, calendar: cet) }

    @Test func hourlyBucketsUseLocalTime() throws {
        let a = try agg()
        let h = a.hourSeries("2026-12-02").hours
        #expect(h[0] == 10)  // 23:30Z the day before
        #expect(h[9] == 20)  // 08:30Z and 08:45Z
        #expect(h[11] == 25)
        #expect(h.reduce(0, +) == 55)
        #expect(a.hourSeries("2026-12-01").hours[11] == 14)
    }

    @Test func fourteenDayAverageCoversOnlyThePrecedingWindow() throws {
        let a = try agg()
        let avg = a.hourSeries("2026-12-02").average
        #expect(avg[11] == 2)  // 11-20 and 12-01, both 11:00 local
        #expect(avg[0] == 0)  // the 00:30 row belongs to today, not to the average
        #expect(avg.reduce(0, +) == 2)  // 11-17 (99 XP) is 15 days back: out
        #expect(a.hourSeries("2026-12-01").average[11] == 113.0 / 14)  // 11-17 and 11-20 are inside its window
    }

    @Test func thirtyDaySeriesIsZeroFilledAndEndsToday() throws {
        let s = try agg().xpSeries
        #expect(s.count == 30 && s.last?.day == "2026-12-02" && s.first?.day == "2026-11-03")
        #expect(s.last?.value == 55)
        #expect(s.first { $0.day == "2026-11-30" }?.value == 0)
        #expect(s.first { $0.day == "2026-11-17" }?.value == 99)
    }

    @Test func focusMinutesCountOnlyRunFocusBlocks() throws {
        let a = try agg()
        #expect(a.focusMinutesToday == 35 && a.focusBlocksToday == 2)  // 25 + 10 abandoned, the break is ignored
        #expect(a.focusSeries.count == 14 && a.focusSeries.last?.value == 35)
        #expect(a.focusSeries.first { $0.day == "2026-12-01" }?.value == 25)
        #expect(a.totals("2026-12-01").focusMinutes == 25)
    }

    @Test func dayTotalsAndTimeline() throws {
        let a = try agg()
        #expect(a.totals("2026-12-02") == ChartAggregates.DayTotals(xp: 55, done: 3, focusMinutes: 35, blocks: 2))
        #expect(a.totals("2026-01-01") == ChartAggregates.DayTotals(xp: 0, done: 0, focusMinutes: 0, blocks: 0))
        let t = a.timeline("2026-12-02")
        #expect(t.map(\.title) == ["cockpit:A-4", "second", "first", "after midnight"])  // newest first
        #expect(t[0].minutes == 25)
        #expect(t[0].xp == 25)
        #expect(t[1].minutes == nil)
        #expect(a.timeline("2026-12-03").isEmpty)
    }

    @Test func xpPerHourStartsAtTheFirstWin() throws {
        let a = try agg()
        // First row today is 00:30 local (23:30Z); at 02:30 local two hours have passed.
        let now = ISO8601DateFormatter().date(from: "2026-12-02T01:30:00Z")!
        #expect(a.xpPerHour(xpToday: 55, now: now) == 28)
        #expect(a.xpPerHour(xpToday: 55, now: a.firstWinToday!.addingTimeInterval(60)) == 55)  // under an hour counts as one
        let empty = ChartAggregates(board: try board(log: "[]", days: "[]"), calendar: cet)
        #expect(empty.xpPerHour(xpToday: 0, now: Date()) == 0)
    }

    @Test func gridEndsInTheWeekOfToday() throws {
        let a = try agg()
        let g = a.grid(weeks: 3)
        #expect(g.count == 3)
        #expect(g.allSatisfy { $0.count == 7 })
        #expect(g[2][0].day == "2026-11-30")
        #expect(g[2][2] == ChartAggregates.Cell(day: "2026-12-02", xp: 55, future: false))
        #expect(g[2][3].future && !g[2][1].future)
        #expect(g[0][0].day == "2026-11-16")
        #expect(g.flatMap { $0 }.first { $0.day == "2026-11-17" }?.xp == 99)
        #expect(a.maxDayXP == 99)
        #expect(a.shift("2026-12-01", by: -1) == "2026-11-30")
        #expect(a.shift("2026-12-31", by: 1) == "2027-01-01")
    }

    @Test func clientBarsAndProjectCardsFromTheSample() throws {
        let b = try Board.decoder.decode(Board.self, from: fixture("board-sample"))
        let a = ChartAggregates(board: b, calendar: cet)
        for c in a.clients {
            let acc = b.accounts.first { $0.name == c.account }!
            #expect(c.overdue == acc.counts.overdue && c.overdue + c.open == acc.counts.open && c.waiting == acc.counts.waiting)
        }
        #expect(a.projects.allSatisfy { $0.open > 0 && $0.progress >= 0 && $0.progress <= 1 })
        #expect(a.activeDays == b.days.map(\.day).sorted(by: >))
    }
}
