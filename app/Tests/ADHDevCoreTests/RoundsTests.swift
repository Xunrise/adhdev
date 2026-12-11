import Foundation
import Testing
@testable import ADHDevCore

private func at(_ s: Double) -> Date { Date(timeIntervalSinceReferenceDate: s) }

/// A clock the test moves by hand.
private final class Ticker: @unchecked Sendable {
    var now = at(1000)
    func advance(_ s: Double) { now = now.addingTimeInterval(s) }
}

struct RoundDecodingTests {
    @Test func decodesFinishedRoundsWithTheirBreakdown() throws {
        let rounds = try Board.decoder.decode([RoundRecord].self, from: fixture("rounds-sample"))
        let r = rounds[0]
        #expect(r.id == 2 && r.fight == 3 && r.completed && r.xp == 172)
        #expect(r.lineup == [.init(key: "COC-1", solo: false, objectives: true), .init(key: "COC-2", solo: true, objectives: false)])
        #expect(r.breakdown.base == 50 && r.breakdown.combo == 1.6 && r.breakdown.prep == 12)
        #expect(r.breakdown.signals["tool"] == 7)
        #expect(r.carry.map(\.key) == ["COC-2"], "the undefeated boss carries over")
        #expect(rounds[1].fight == nil && !rounds[1].completed && rounds[1].carry.isEmpty)
    }

    @Test func decodesOffersAndDropsUnknownTypes() throws {
        let v = try Board.decoder.decode(SessionView.self, from: fixture("session-offers"))
        #expect(v.state == .turn && v.offers.count == 2)
        guard case .quest(let q) = v.offers[0], case .adventure(let a) = v.offers[1] else { Issue.record("wrong offer types"); return }
        #expect(q == Quest(title: "parse the export", why: "needed for the report", objectives: ["read the file", "write the parser"], key: "DEM-1"))
        #expect(a.title == "Ship it" && a.key == nil && a.quests.map(\.title) == ["step one", "step two"])
        #expect(v.offers[0].id != v.offers[1].id)
    }

    @Test func aSessionWithoutOffersDecodes() throws {
        let v = try Board.decoder.decode(SessionView.self, from: Data(#"{"key":"quest:home","state":"none"}"#.utf8))
        #expect(v.offers.isEmpty && v.state == .none)
    }

    @Test func aQuestEncodesTheShapeQuestAcceptReads() throws {
        let data = try JSONEncoder().encode(Quest(title: "t", why: "w", objectives: ["a"], key: nil))
        let o = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(o["title"] as? String == "t" && o["objectives"] as? [String] == ["a"] && o["key"] == nil)
    }

    @Test func theQuestGiverSessionIsPerProject() {
        #expect(QuestGiver.key(project: "PSA") == "quest:PSA")
        #expect(QuestGiver.key(project: "") == "quest:home" && QuestGiver.key(project: nil) == "quest:home")
    }
}

struct RoundSummaryTests {
    private func record(_ i: Int = 0) throws -> RoundRecord { try Board.decoder.decode([RoundRecord].self, from: fixture("rounds-sample"))[i] }

    @Test func aCompletedRoundHasFiveLinesAndAnAbandonedOneHasSix() throws {
        let l = RoundSummary.lines(try record())
        #expect(l.map(\.id) == ["focus", "bounties", "combo", "sweep", "prep"])
        #expect(l[0].detail == "25 min × 2" && l[1].detail == "COC-1" && l[3].detail == "1/2 defeated")
        #expect(l[2].detail == "average tier · tool 7, read 4, prompt 3")
        let a = RoundSummary.lines(try record(1))
        #expect(a.map(\.id) == ["focus", "bounties", "combo", "sweep", "completion", "prep"])
        #expect(a[4].detail == "under 5 minutes pays nothing" && a[1].detail == "no boss fell")
    }

    @Test func linesCountUpFromTheirStartingValue() throws {
        let l = RoundSummary.lines(try record())
        #expect(l[0].text(progress: 0) == "0" && l[0].text(progress: 1) == "50" && l[0].text(progress: 0.5) == "25")
        #expect(l[2].text(progress: 0) == "×1.00" && l[2].text(progress: 1) == "×1.60")
        #expect(l[4].text(progress: 1) == "+12")
        #expect(l[0].text(progress: 7) == "50", "progress is clamped")
        let zero = SummaryLine(id: "z", label: "z", detail: "", value: -0.0, format: .number)
        #expect(zero.text(progress: 1) == "0", "no negative zero")
    }

    @Test func linesStartOneAfterAnother() {
        #expect(RoundSummary.progress(line: 0, at: 0) == 0)
        #expect(RoundSummary.progress(line: 1, at: 0.3) == 0)
        #expect(RoundSummary.progress(line: 0, at: 0.5) == 1)
        #expect(RoundSummary.progress(line: 2, at: 0.6) == 0 && RoundSummary.progress(line: 2, at: 0.85) > 0)
        #expect(RoundSummary.duration(lines: 5) == 2.0)
    }
}

struct RewardPreviewTests {
    @Test func theLineupIsWorthBasePlusBountiesTimesSweep() {
        // 25 min = 50; one Claude boss 40 + one solo 25 = 65; sweep 1 + 0.25 x 2 = 1.5; prep 12
        let r = RewardPreview.estimate([.init(solo: false, objectives: false), .init(solo: true, objectives: false)], minutes: 25, prep: 12)
        #expect(r.base == 50 && r.bounties == 65 && r.sweep == 1.5 && r.prep == 12)
        #expect(r.total(tier: 1) == Int(((50 + 65) * 1.5 + 12).rounded()))
        #expect(r.total(tier: 3) == Int(((50 + 65) * 3 * 1.5 + 12).rounded()))
        #expect(r.floor(tier: 1) == 62)
    }

    @Test func groomedBossesPayAQuarterMore() {
        let r = RewardPreview.estimate([.init(solo: false, objectives: true), .init(solo: true, objectives: true)], minutes: 10, prep: 0)
        #expect(r.bounties == 40 * 1.25 + 25 * 1.25)
    }

    @Test func phaseClearsAreMultipliedByTheTier() {
        let r = RewardPreview.estimate([.init(solo: false, objectives: false)], minutes: 25, prep: 0, clears: 2)
        #expect(r.bounties == 40 + 120)
        #expect(r.total(tier: 3) == Int(((50 + 160) * 3 * 1.25).rounded()))
    }

    @Test func anEmptyLineupHasNoSweepOrBounty() {
        let r = RewardPreview.estimate([], minutes: 15, prep: 0)
        #expect(r.sweep == 1 && r.bounties == 0 && r.total(tier: 2) == 60)
    }
}

struct ComboGaugeTests {
    @Test func tintsFollowTheTiers() {
        #expect([1, 1.5, 2, 3].map(ComboGauge.tint) == [.calm, .warm, .hot, .blazing])
        #expect([1, 1.5, 2, 3].map(ComboGauge.label) == ["×1", "×1.5", "×2", "×3"])
    }

    @Test func fractionAndTicksSpanTheMeter() {
        #expect(ComboGauge.fraction(0) == 0 && ComboGauge.fraction(2.2) == 1 && ComboGauge.fraction(9) == 1 && ComboGauge.fraction(-1) == 0)
        #expect(abs(ComboGauge.fraction(1.1) - 0.5) < 1e-9)
        let t = ComboGauge.tickOffsets()
        #expect(t.count == 3 && abs(t[0] - 120 * 0.5 / 2.2) < 1e-9 && abs(t[2] - 120 * 1.6 / 2.2) < 1e-9)
    }
}

struct WordTrackerTests {
    private func say(_ words: Int, kind: String = "say") -> Segment { Segment(kind: kind, text: Array(repeating: "w", count: words).joined(separator: " ")) }

    @Test func onlySayAndAskWordsCount() {
        #expect(WordTracker.words([say(3), say(2, kind: "ask"), say(9, kind: "status"), say(4, kind: "warn")]) == 5)
    }

    @Test func theFirstLookIsABaselineAndGrowthPays() {
        var t = WordTracker()
        #expect(t.observe("A", segments: [say(40)]) == 0, "text from before the round does not pay")
        #expect(t.observe("A", segments: [say(40)]) == 0)
        #expect(t.observe("A", segments: [say(65)]) == 25)
        #expect(t.observe("B", segments: [say(10)]) == 0, "bosses are tracked apart")
        #expect(t.observe("B", segments: [say(12)]) == 2)
    }

    @Test func aShrinkingCountRebasesWithoutCredit() {
        var t = WordTracker()
        _ = t.observe("A", segments: [say(100)])
        #expect(t.observe("A", segments: [say(5)]) == 0, "a new turn starts from scratch")
        #expect(t.observe("A", segments: [say(20)]) == 15)
    }

    @Test func resetForgetsTheBaselines() {
        var t = WordTracker()
        _ = t.observe("A", segments: [say(10)])
        t.reset()
        #expect(t.observe("A", segments: [say(30)]) == 0)
    }
}

struct ReadBudgetTests {
    private func budget(_ c: Ticker) -> ReadBudget { ReadBudget(clock: { c.now }) }

    @Test func wordsBecomeSecondsAt230WordsPerMinute() {
        var b = ReadBudget()
        b.add(words: 230)
        #expect(abs(b.budget - 60) < 1e-9)
    }

    @Test func spendsOneSecondPerTickWhileTheUserLooksAndBatchesTheCredit() {
        let c = Ticker()
        var b = budget(c)
        b.add(words: 115)  // 30 s
        var posted = [Double]()
        for _ in 0..<12 {
            c.advance(1)
            if let s = b.tick(visible: true, active: true, lastInput: c.now.addingTimeInterval(-1)) { posted.append(s) }
        }
        #expect(posted == [5, 5], "a batch every 5 seconds, 12 ticks leave 2 pending")
        #expect(abs(b.budget - 18) < 1e-6)
        #expect(abs(b.pending - 2) < 1e-6)
    }

    @Test func nothingIsSpentUnlessBattleVisibleAppActiveAndInputRecent() {
        let c = Ticker()
        var b = budget(c)
        b.add(words: 230)
        c.advance(1)
        #expect(b.tick(visible: false, active: true, lastInput: c.now) == nil)
        c.advance(1)
        #expect(b.tick(visible: true, active: false, lastInput: c.now) == nil)
        c.advance(1)
        #expect(b.tick(visible: true, active: true, lastInput: c.now.addingTimeInterval(-10.5)) == nil, "input older than 10 s")
        #expect(b.budget == 60 && b.pending == 0)
        c.advance(1)
        _ = b.tick(visible: true, active: true, lastInput: c.now.addingTimeInterval(-10))
        #expect(abs(b.budget - 59) < 1e-9, "exactly 10 s old still counts")
    }

    @Test func theLastPartialBatchIsPostedWhenTheBudgetRunsDry() {
        let c = Ticker()
        var b = budget(c)
        b.add(words: 23)  // 6 s
        var posted = [Double]()
        for _ in 0..<8 {
            c.advance(1)
            if let s = b.tick(visible: true, active: true, lastInput: c.now) { posted.append(s) }
        }
        #expect(posted.count == 2 && abs(posted[0] - 5) < 1e-6 && abs(posted[1] - 1.0) < 1e-6)
        #expect(b.budget == 0 && b.pending == 0)
    }

    @Test func aStalledTimerNeverCreditsMoreThanTwoSeconds() {
        let c = Ticker()
        var b = budget(c)
        b.add(words: 230)
        c.advance(1)
        _ = b.tick(visible: true, active: true, lastInput: c.now)
        c.advance(30)  // the app was suspended
        _ = b.tick(visible: true, active: true, lastInput: c.now)
        #expect(abs(b.budget - 57) < 1e-9)
    }

    @Test func resetDropsTheBudget() {
        var b = ReadBudget()
        b.add(words: 100)
        b.reset()
        #expect(b.budget == 0 && b.pending == 0)
    }
}

struct PrepClockTests {
    @Test func countsOnlyWhileVisibleActiveAndRecentlyUsed() {
        let c = Ticker()
        var p = PrepClock(clock: { c.now })
        func tick(visible: Bool = true, active: Bool = true, idle: Double = 1) {
            c.advance(1)
            p.tick(visible: visible, active: active, lastInput: c.now.addingTimeInterval(-idle))
        }
        tick(); tick()
        #expect(p.seconds == 2)
        tick(visible: false); tick(active: false); tick(idle: 21)
        #expect(p.seconds == 2)
        tick(idle: 20)
        #expect(p.seconds == 3, "20 s of idle time still counts")
    }

    @Test func wholeMinutesAreReportedOnceAndCappedAtTen() {
        let c = Ticker()
        var p = PrepClock(clock: { c.now })
        func run(_ seconds: Int) { for _ in 0..<seconds { c.advance(1); p.tick(visible: true, active: true, lastInput: c.now) } }
        run(59)
        #expect(p.due() == nil)
        run(1)
        #expect(p.due() == 1 && p.due() == nil)
        run(60 * 3 + 30)
        #expect(p.due() == 3)
        run(60 * 30)
        #expect(p.due() == 6, "4 + 6 reaches the cap of 10")
        run(600)
        #expect(p.due() == nil)
        p.reset()
        run(120)
        #expect(p.due() == 2, "a new round starts afresh")
    }
}

struct ChecklistTests {
    @Test func detectsObjectives() {
        #expect(Checklist.has("why\n\n- [ ] one\n- [x] two"))
        #expect(Checklist.has("  * [ ] indented"))
        #expect(!Checklist.has("just text\n- plain bullet"))
        #expect(!Checklist.has(""))
    }
}
