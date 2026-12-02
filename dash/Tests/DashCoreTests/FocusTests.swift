import Foundation
import Testing
@testable import DashCore

private var cet: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(secondsFromGMT: 3600)!
    c.firstWeekday = 2
    return c
}

private func block(_ id: Int = 1, plannedMin: Int = 25, started: String = "2026-12-02T09:00:00Z") -> ActiveBlock {
    ActiveBlock(id: id, plannedMin: plannedMin, startedAt: Formatting.timestamp(started))
}

private func at(_ s: String) -> Date { Formatting.timestamp(s)! }

struct FocusLiveTests {
    @Test func decodesTheLiveFieldsOfTheSample() throws {
        let live = try Board.decoder.decode(Live.self, from: fixture("board-sample"))
        let a = try #require(live.focus?.active)
        #expect(a.ref == "cockpit:COC-1" && a.plannedMin == 25 && !a.isBreak)
        #expect(a.startedAt == at("2026-12-02T10:50:00Z"))
        #expect(live.focus?.last == LastBlock(id: 1, kind: "focus", ref: "cockpit:CLO-1", outcome: "completed", ended: "2026-12-02T09:25:00.000Z", breakMin: 5))
        #expect(live.round?.lineup == [.init(key: "COC-1", solo: false, objectives: true)] && live.round?.fight == nil)
    }

    @Test func aBoardWithoutFocusDecodes() throws {
        let live = try JSONDecoder().decode(Live.self, from: Data(#"{"rev":"r","focus":{"active":null,"last":null},"round":null}"#.utf8))
        #expect(live.focus == FocusLive(active: nil, last: nil) && live.round == nil)
    }
}

struct FocusTimerTests {
    @Test func remainingCountsDownFromTheDaemonTimestamp() {
        let b = block()
        #expect(FocusTimer.remaining(b, now: at("2026-12-02T09:10:00Z")) == 900)
        #expect(FocusTimer.remaining(b, now: at("2026-12-02T09:25:30Z")) == -30)
        #expect(FocusTimer.fraction(b, now: at("2026-12-02T09:12:30Z")) == 0.5)
        #expect(FocusTimer.fraction(b, now: at("2026-12-02T09:30:00Z")) == 0)
        #expect(FocusTimer.fraction(b, now: at("2026-12-02T08:59:00Z")) == 1)
    }

    @Test func toneIsGreenOrangeUnderAMinuteAndCyanForBreaks() {
        #expect(FocusTimer.tone(isBreak: false, remaining: 300) == .focus)
        #expect(FocusTimer.tone(isBreak: false, remaining: 60) == .focus)
        #expect(FocusTimer.tone(isBreak: false, remaining: 59.9) == .warning)
        #expect(FocusTimer.tone(isBreak: true, remaining: 10) == .rest)
    }

    @Test func theLastTenSecondsTick() {
        #expect(FocusTimer.tickSecond(10) == nil)
        #expect(FocusTimer.tickSecond(9.5) == 9)
        #expect(FocusTimer.tickSecond(0.2) == 0)
        #expect(FocusTimer.tickSecond(0) == nil && FocusTimer.tickSecond(-3) == nil)
    }

    @Test func adjustingStaysWithinFiveAndAHundredTwentyAndInTheFuture() {
        let now = at("2026-12-02T09:10:00Z")
        #expect(FocusTimer.adjusted(block(), by: 5, now: now) == 30)
        #expect(FocusTimer.adjusted(block(), by: -5, now: now) == 20)
        #expect(FocusTimer.adjusted(block(plannedMin: 5), by: -5, now: now) == nil)
        #expect(FocusTimer.adjusted(block(plannedMin: 120), by: 5, now: now) == nil)
        // 14 minutes in: shortening to 10 would end it already.
        #expect(FocusTimer.adjusted(block(plannedMin: 15), by: -5, now: at("2026-12-02T09:14:00Z")) == nil)
        #expect(FocusTimer.clamp(2) == 5 && FocusTimer.clamp(500) == 120 && FocusTimer.clamp(25) == 25)
    }

    @Test func aBreakIsOfferedOnlyAfterACompletedBlockThatIsStillFresh() {
        let last = LastBlock(id: 4, kind: "focus", ref: nil, outcome: "completed", ended: "2026-12-02T09:25:00Z", breakMin: 15)
        let idle = FocusLive(active: nil, last: last)
        let now = at("2026-12-02T09:30:00Z")
        #expect(FocusTimer.breakOffer(idle, dismissed: nil, now: now) == 15)
        #expect(FocusTimer.breakOffer(idle, dismissed: 4, now: now) == nil)
        #expect(FocusTimer.breakOffer(idle, dismissed: nil, now: at("2026-12-02T09:56:00Z")) == nil)
        #expect(FocusTimer.breakOffer(FocusLive(active: block(), last: last), dismissed: nil, now: now) == nil)
        let abandoned = LastBlock(id: 5, kind: "focus", ref: nil, outcome: "abandoned", ended: "2026-12-02T09:25:00Z", breakMin: nil)
        #expect(FocusTimer.breakOffer(FocusLive(active: nil, last: abandoned), dismissed: nil, now: now) == nil)
        #expect(FocusTimer.breakOffer(nil, dismissed: nil, now: now) == nil)
    }
}

/// Today is 2026-12-02 (Wednesday); 7 days = 11-26...12-02, the week before = 11-19...11-25.
struct FocusStatsTests {
    static let blocks = [
        FocusBlock(id: 9, ref: "cockpit:A-4", plannedMin: 25, started: "2026-12-02T09:35:00.000Z", ended: "2026-12-02T10:00:00.000Z"),
        FocusBlock(id: 8, plannedMin: 25, started: "2026-12-02T10:30:00Z", ended: "2026-12-02T10:40:00Z", outcome: "abandoned"),
        FocusBlock(id: 7, kind: "break", plannedMin: 5, started: "2026-12-02T10:40:00Z", ended: "2026-12-02T10:45:00Z"),
        FocusBlock(id: 6, plannedMin: 25, started: "2026-12-02T12:00:00Z", ended: "2026-12-02T12:02:00Z", outcome: "superseded"),
        FocusBlock(id: 5, ref: "secretary:n1", plannedMin: 25, started: "2026-12-01T09:00:00Z", ended: "2026-12-01T09:25:00Z"),
        FocusBlock(id: 4, plannedMin: 50, started: "2026-11-25T09:00:00Z", ended: "2026-11-25T09:50:00Z"),
        FocusBlock(id: 3, plannedMin: 25, started: "2026-10-01T09:00:00Z", ended: "2026-10-01T09:25:00Z"),
    ]

    func stats() -> FocusStats {
        FocusStats(blocks: Self.blocks, today: "2026-12-02", calendar: cet) { $0 == "cockpit:A-4" ? "PSA" : nil }
    }

    @Test func tilesCountTodayTheWeekAndTheWeekBefore() {
        let s = stats()
        #expect(s.minutesToday == 37 && s.finishedToday == 1)  // 25 finished + 10 abandoned + 2 superseded
        #expect(s.minutes7 == 62 && s.minutesPrev7 == 50)
        #expect(s.vsPrevWeek == 24)
        #expect(s.breaks == 1)
    }

    @Test func completionRateSkipsSupersededBlocksAndAverageOnlyFinished() {
        let s = stats()
        #expect(s.finished == 4 && s.rated == 5)  // 9, 5, 4, 3 finished; 8 abandoned; 6 superseded
        #expect(s.completionRate == 80)
        #expect(s.avgFinished == 31)  // (25 + 25 + 50 + 25) / 4 = 31.25
    }

    @Test func theStreakCountsConsecutiveDaysWithAFinishedBlock() {
        #expect(stats().streak == 2)  // today and yesterday; 11-30 has none
        // No finished block today yet: the streak runs to yesterday.
        let s = FocusStats(blocks: Array(Self.blocks.dropFirst(4)), today: "2026-12-02", calendar: cet)
        #expect(s.streak == 1)
        #expect(FocusStats(blocks: [], today: "2026-12-02", calendar: cet).streak == 0)
    }

    @Test func thirtyZeroFilledDaysSplitFinishedFromAbandoned() {
        let d = stats().dayMinutes
        #expect(d.count == 30 && d.first?.day == "2026-11-03" && d.last?.day == "2026-12-02")
        #expect(d.last == .init(day: "2026-12-02", finished: 25, abandoned: 12))
        #expect(d.first(where: { $0.day == "2026-11-25" }) == .init(day: "2026-11-25", finished: 50, abandoned: 0))
        #expect(d.first(where: { $0.day == "2026-11-26" })?.finished == 0)
        #expect(!d.contains { $0.day == "2026-10-01" })
    }

    @Test func theHeatmapIsMondayFirstInLocalTimeAndCountsFinishedBlocks() {
        let h = stats().heatmap
        #expect(h.count == 7 && h.allSatisfy { $0.count == 24 })
        #expect(h[2][10] == 75)  // Wed 10:35 local (09:35Z) plus last Wednesday's 50-minute block at 10:00
        #expect(h[1][10] == 25)  // Tue
        #expect(h[3][10] == 25)  // 2026-10-01, a Thursday
        #expect(h[2][11] == 0)  // the abandoned block (11:30 local) is not in it
        let total: Int = h.map { $0.reduce(0, +) }.reduce(0, +)
        #expect(total == 125)
    }

    @Test func minutesPerClientIncludeAbandonedAndFreeFocus() {
        #expect(stats().clients == [
            .init(name: "Free focus", minutes: 62),  // 10 + 2 + 50; the October block is outside the 30 days
            .init(name: "Other", minutes: 25),  // ties sort by name
            .init(name: "PSA", minutes: 25),
        ])
    }

    @Test func sessionsKeepTheDaemonOrderWithActualAndPlannedMinutes() {
        let s = stats().sessions
        #expect(s.count == 7 && s.first?.id == 9)
        #expect(s[0].actual == 25 && s[0].planned == 25 && s[0].outcome == "completed" && s[0].ref == "cockpit:A-4")
        #expect(s[1].actual == 10 && s[1].outcome == "abandoned")
        #expect(s[2].isBreak)
    }

    @Test func aBlockThatRanLongerThanPlannedCountsThePlan() {
        let b = FocusBlock(id: 1, plannedMin: 25, started: "2026-12-02T09:00:00Z", ended: "2026-12-02T09:40:00Z")
        #expect(FocusStats(blocks: [b], today: "2026-12-02", calendar: cet).minutesToday == 25)
    }
}
