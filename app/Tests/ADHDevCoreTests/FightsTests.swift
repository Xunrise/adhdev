import Foundation
import Testing
@testable import ADHDevCore

private func view(_ json: String) throws -> SessionView {
    try Board.decoder.decode(SessionView.self, from: Data(json.utf8))
}

private func sv(state: String = "working", log: [String] = [], tools: [String] = [], segments: String = "[]") throws -> SessionView {
    let entries = log.enumerated().map { i, r in #"{"role":"\#(r)","text":"\#(r) \#(i)","at":"2026-12-02T10:00:0\#(i)Z"}"# }
    let calls = tools.map { #"{"id":"\#($0)","title":"tool \#($0)","kind":"read","status":"completed"}"# }
    return try view(#"{"key":"K-1","state":"\#(state)","segments":\#(segments),"tools":[\#(calls.joined(separator: ","))],"log":[\#(entries.joined(separator: ","))]}"#)
}

struct FightsModelTests {
    @Test func decodesTheDaemonsFightList() throws {
        let fights = try Board.decoder.decode([Fight].self, from: try fixture("fights-sample"))
        let f = try #require(fights.first)
        #expect(f.id == 1 && f.bosses.map(\.key) == ["DEM-1", "DEM-2"])
        let (claude, solo) = (f.bosses[0], f.bosses[1])
        #expect(claude.agent && claude.session.state == .working && claude.session.status == "reading")
        #expect(claude.session.segments.map(\.kind) == ["status", "say"] && claude.objectives == Objectives(done: 1, total: 2))
        // A solo boss's card is only its state.
        #expect(!solo.agent && solo.session.state == .solo && solo.session.segments.isEmpty && solo.session.context == nil)
    }

    @Test func decodesTheFullViewAndTheNoSessionStub() throws {
        let v = try view(#"""
        {"key":"K-1","session":"abc","cwd":"/r","state":"needs","message":"hi","thought":"","segments":[{"kind":"say","text":"hello"}],
         "status":"reading","offers":[],"tools":[{"id":"t1","title":"Run tests","kind":"execute","status":"pending"}],
         "permission":{"title":"Run npm test","kind":"execute","options":[{"optionId":"allow","name":"Allow","kind":"allow_once"},{"optionId":"no","name":"Reject","kind":"reject_once"}]},
         "context":{"used":146000,"size":200000,"estimated":false},"log":[{"role":"user","text":"go","at":"2026-12-02T10:00:00.123Z"}],
         "stop_reason":"cancelled","error":null,"resumable":true}
        """#)
        #expect(v.state == .needs && v.stopReason == "cancelled" && v.resumable == true)
        #expect(v.permission?.options.map(\.isAllow) == [true, false])
        #expect(v.context == Context(used: 146_000, size: 200_000, estimated: false))
        #expect(try view(#"{"key":"K-2","state":"none"}"#).state == SessionState.none)
        #expect(try view(#"{"key":"K-2","state":"paused"}"#).state == .other("paused"))
    }
}

struct BossBarsTests {
    @Test func hpIsTheRemainingObjectives() {
        #expect(BossBars.hp(Objectives(done: 0, total: 0)) == 1)
        #expect(BossBars.hp(Objectives(done: 1, total: 4)) == 0.75)
        #expect(BossBars.hp(Objectives(done: 4, total: 4)) == 0)
        #expect(BossBars.hp(Objectives(done: 9, total: 4)) == 0)
    }

    @Test func manaIsTheFreeContextWithAmberAndRedThresholds() {
        #expect(BossBars.manaFree(nil) == nil)
        #expect(BossBars.manaFree(Context(used: 50_000, size: 200_000, estimated: false)) == 0.75)
        #expect(BossBars.manaFree(Context(used: 300_000, size: 200_000, estimated: false)) == 0)
        #expect(BossBars.manaLevel(free: 0.5) == .normal)
        #expect(BossBars.manaLevel(free: 0.30) == .normal && BossBars.manaLevel(free: 0.299) == .low)
        #expect(BossBars.manaLevel(free: 0.15) == .low && BossBars.manaLevel(free: 0.149) == .critical)
    }

    @Test func manaLabelUsesTheRealWindowSize() {
        #expect(BossBars.manaLabel(Context(used: 54_000, size: 200_000, estimated: false)) == "146k of 200k free")
        #expect(BossBars.manaLabel(Context(used: 100_000, size: 1_000_000, estimated: true)) == "~900k of 1000k free")
        #expect(BossBars.manaLabel(nil) == "—")
    }
}

struct BossLookTests {
    @Test func theLookFollowsTheSession() {
        #expect(BossLook.of(.working).scurries && BossLook.of(.working).crab == .boss)
        #expect(BossLook.of(.needs).shakes && BossLook.of(.needs).crab == .alarm)
        #expect(!BossLook.of(.turn).scurries && BossLook.of(.turn).crab == .boss && BossLook.of(.turn).pill == .turn)
        for s: SessionState in [.ended, .solo, .none] { #expect(BossLook.of(s).crab == .idle && BossLook.of(s).still) }
    }

    @Test func theViewOverridesTheCardWhenThereIsOne() throws {
        let card = try Board.decoder.decode(Card.self, from: Data(#"{"state":"working","segments":[{"kind":"say","text":"old"}]}"#.utf8))
        #expect(Face(card: card, view: nil).state == .working)
        let v = try sv(state: "turn", segments: #"[{"kind":"say","text":"new"}]"#)
        let f = Face(card: card, view: v)
        #expect(f.state == .turn && Dialogue.text(f) == "new")
    }
}

struct DialogueTests {
    @Test func theDialogueIsTheReplyOrThePermissionAsk() throws {
        let segs = try sv(segments: #"[{"kind":"status","text":"x"},{"kind":"say","text":"one"},{"kind":"warn","text":"w"},{"kind":"ask","text":"two?"}]"#).segments
        let card = try Board.decoder.decode(Card.self, from: Data(#"{"state":"turn"}"#.utf8))
        let say = Face(card: card, view: try sv(state: "turn", segments: #"[{"kind":"say","text":"one"},{"kind":"ask","text":"two?"}]"#))
        #expect(Dialogue.spoken(segs) == "one\ntwo?" && Dialogue.text(say) == "one\ntwo?")
        let needs = try sv(state: "needs")
        let permission = try view(#"{"key":"K","state":"needs","permission":{"title":"Run ls","options":[]}}"#)
        #expect(Dialogue.text(Face(card: card, view: permission)) == "Permission needed: Run ls")
        #expect(Dialogue.bubble(Face(card: card, view: permission)) == "! Permission: Run ls")
        #expect(Dialogue.text(Face(card: card, view: needs)).hasPrefix("Permission needed"))
    }

    @Test func longRepliesKeepTheirTail() throws {
        let long = String(repeating: "a", count: 1000) + "END"
        let v = try sv(state: "turn", segments: #"[{"kind":"say","text":"\#(long)"}]"#)
        let t = Dialogue.text(Face(card: try Board.decoder.decode(Card.self, from: Data(#"{"state":"turn"}"#.utf8)), view: v))
        #expect(t.count == Dialogue.tailLimit && t.hasSuffix("END"))
    }

    @Test func theTypewriterRevealsAtItsRateAndClamps() {
        #expect(Dialogue.visibleCount(total: 100, elapsed: 0) == 0)
        #expect(Dialogue.visibleCount(total: 100, elapsed: 1) == 55)
        #expect(Dialogue.visibleCount(total: 100, elapsed: 10) == 100)
        #expect(Dialogue.visibleCount(total: 100, elapsed: -1) == 0)
        #expect(Dialogue.revealDuration(total: 110) == 2)
    }
}

struct BossEventsTests {
    @Test func aFinishedTurnOrAPermissionRequestIsAnAttack() throws {
        #expect(BossEvents.between(try sv(state: "working"), try sv(state: "turn")) == [.attack(needsYou: false)])
        #expect(BossEvents.between(try sv(state: "working"), try sv(state: "needs")) == [.attack(needsYou: true)])
        #expect(BossEvents.between(try sv(state: "turn"), try sv(state: "turn")).isEmpty)
        #expect(BossEvents.between(try sv(state: "turn"), try sv(state: "working")).isEmpty)
    }

    @Test func newLogEntriesDriveWarningsErrorsAndStatus() throws {
        let old = try sv(log: ["user", "say"])
        let new = try sv(log: ["user", "say", "warn", "status", "error", "say"])
        #expect(BossEvents.between(old, new) == [.warn("warn 2"), .status, .error("error 4")])
        #expect(BossEvents.between(new, new).isEmpty)
    }

    @Test func aLogWindowThatMovedOnCountsOnlyItsNewestEntries() throws {
        let old = try sv(log: ["say"])
        let new = try sv(log: ["warn", "say", "say", "say", "say", "say", "error"])
        #expect(BossEvents.between(old, new).contains(.error("error 6")))
    }

    @Test func newToolIdsThrowSparksEvenWhenTheListIsFull() throws {
        let old = try sv(tools: ["t1", "t2"])
        #expect(BossEvents.between(old, try sv(tools: ["t1", "t2", "t3"])) == [.tool("tool t3")])
        // The daemon keeps the last 8: an old id falling off is not an event.
        #expect(BossEvents.between(old, try sv(tools: ["t2"])).isEmpty)
    }
}

struct CombatLogTests {
    private let a = [SessionLogEntry(role: "user", text: "a1", at: "2026-12-02T10:00:05Z"), SessionLogEntry(role: "say", text: "a2", at: "2026-12-02T10:00:20Z")]
    private let b = [SessionLogEntry(role: "tool", text: "b1", at: "2026-12-02T10:00:10.500Z"), SessionLogEntry(role: "turn", text: nil, at: nil)]

    @Test func mergesByTimeAndKeepsTiesInOrder() {
        let rows = CombatLog.merge([("A", a), ("B", b)])
        // The entry without a time sorts first.
        #expect(rows.map(\.entry.text) == [nil, "a1", "b1", "a2"] && rows.map(\.key) == ["B", "A", "B", "A"])
    }

    @Test func theFilterKeepsOneTargetAndTheLimitTheNewest() {
        #expect(CombatLog.merge([("A", a), ("B", b)], filter: .target("A")).map(\.entry.text) == ["a1", "a2"])
        #expect(CombatLog.merge([("A", a), ("B", b)], limit: 2).map(\.entry.text) == ["b1", "a2"])
    }

    @Test func everyRoleHasAnIcon() {
        for r in ["user", "say", "ask", "status", "warn", "error", "tool", "answer", "turn", "note"] { #expect(!CombatLog.look(r).icon.isEmpty) }
        #expect(CombatLog.look("error").tone == .error && CombatLog.look("warn").tone == .warn)
    }
}

struct QuestAndComboTests {
    @Test func objectivesAreTheListLines() {
        let lines = QuestBody.parse("Fix it\n\n- [ ] one\n- [x] two\n* three\n")
        #expect(lines == [.text("Fix it"), .objective("one", done: false), .objective("two", done: true), .objective("three", done: false)])
    }

    @Test func theChordClimbsWithTheTier() {
        #expect([nil, 1.0, 1.5, 2.0, 3.0].map { Combo.step(tier: $0) } == [1, 1, 2, 3, 4])
    }
}
