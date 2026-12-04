import Foundation
import Testing
@testable import ADHDevCore

struct WorkflowTests {
    private func gate(_ p: Phase?, ready: Bool? = true, confirmed: Bool? = nil, _ s: SessionState = .turn) -> (gate: Gate, enabled: Bool)? {
        Workflow.gate(phase: p, ready: ready, confirmed: confirmed, state: s)
    }

    @Test func theGateTableAndItsCannedReplies() {
        #expect(gate(.proto)?.gate == .feelsRight && gate(.proto)?.enabled == true)
        #expect(gate(.proto, confirmed: true)?.gate == .writeRequirements)
        #expect(gate(.spec)?.gate == .planIt)
        #expect(gate(.plan)?.gate == .buildIt)
        #expect(gate(.build)?.gate == .shipIt && gate(.build)?.enabled == true)
        #expect(gate(.ship) == nil && gate(nil) == nil)
        #expect(Gate.allCases.map(\.text) == [
            "Feels right. That's the behavior I want.", "Write the requirements from what we confirmed.",
            "Requirements look good. Plan it.", "Plan approved. Build it.", "Ship it."])
    }

    @Test func buildWhileWorkingShowsADisabledShipIt() {
        #expect(gate(.build, ready: false, .working)?.gate == .shipIt)
        #expect(gate(.build, ready: false, .working)?.enabled == false)
    }

    @Test func notReadyGivesNoGate() {
        for p in Phase.allCases { #expect(gate(p, ready: false) == nil && gate(p, ready: nil) == nil) }
    }

    @Test func onlyAcpSessionsCanSend() {
        #expect(!Workflow.canSend(state: .solo) && !Workflow.canSend(state: .none) && !Workflow.canSend(state: .other("x")))
        for s in [SessionState.starting, .working, .turn, .needs, .ended] { #expect(Workflow.canSend(state: s)) }
    }

    @Test func defeatUnlocksAtShipOrWithoutAWorkflow() {
        #expect(Workflow.defeatUnlocked(phase: nil) && Workflow.defeatUnlocked(phase: .ship))
        #expect(![Phase.proto, .spec, .plan, .build].contains { Workflow.defeatUnlocked(phase: $0) })
        #expect(Workflow.fleeing(phase: .ship, pr: 14) && !Workflow.fleeing(phase: .ship, pr: nil) && !Workflow.fleeing(phase: .build, pr: 14))
    }

    @Test func nextGatesFollowTheLineup() {
        #expect(Workflow.nextGates([.build, .plan, nil, .ship, .build, .proto]) == [.shipIt, .buildIt, .feelsRight])
        #expect(Workflow.nextGates([]).isEmpty)
    }

    private func wh(_ state: String, ahead: Int = 0, pr: Int? = nil) throws -> Where {
        let p = pr.map { #"{"number":\#($0),"state":"OPEN"}"# } ?? "null"
        return try Board.decoder.decode(Where.self, from: Data(#"{"branch":"feat/x","worktree":null,"ahead":\#(ahead),"merged":false,"pr":\#(p),"default":"main","state":"\#(state)"}"#.utf8))
    }

    @Test func whereStatesAndTones() throws {
        #expect(WhereState.of(try wh("proto")) == .throwaway && WhereState.throwaway.tone == .xp)
        #expect(WhereState.of(try wh("unshipped", ahead: 3)) == .ahead(3) && WhereState.ahead(3).tone == .warn)
        #expect(WhereState.of(try wh("pr_open", pr: 14)) == .prOpen(14) && WhereState.prOpen(14).tone == .primary)
        #expect(WhereState.of(try wh("shipped")) == .onMain && WhereState.onMain.tone == .good)
        #expect(WhereState.of(try wh("leftover")) == .worktreeLeft && WhereState.worktreeLeft.tone == .danger)
        #expect(try wh("pr_open", pr: 14).pr?.number == 14 && wh("proto").default == "main")
    }

    @Test func newFieldsDecodeAndOldPayloadsStillDo() throws {
        let item = #"{"ref":"adhd:A-1","source":"adhd","title":"t","status":"doing","overdue":false,"due_this_week":false"#
        let new = try Board.decoder.decode(Item.self, from: Data((item + #","phase":"plan","ready":true,"confirmed":false}"#).utf8))
        #expect(new.phase == .plan && new.ready == true && new.confirmed == false && new.where == nil)
        let old = try Board.decoder.decode(Item.self, from: Data((item + "}").utf8))
        #expect(old.phase == nil && old.ready == nil && old.where == nil)
        let odd = try Board.decoder.decode(Item.self, from: Data((item + #","phase":"launch"}"#).utf8))
        #expect(odd.phase == nil)

        let boss = #"{"key":"K","title":"t","priority":3,"status":"doing","agent":true,"joined":"x","objectives":{"done":0,"total":0},"session":{"state":"turn"},"phase":"ship","ready":true,"pr":14}"#
        let b = try Board.decoder.decode(Boss.self, from: Data(boss.utf8))
        #expect(b.phase == .ship && b.ready == true && b.confirmed == nil && b.pr == 14)
        let fights = try Board.decoder.decode([Fight].self, from: try fixture("fights-sample"))
        #expect(fights.flatMap(\.bosses).allSatisfy { $0.phase == nil && $0.pr == nil })

        let p = try Board.decoder.decode(ProjectInfo.self, from: Data(#"{"name":"P","repo":"r","repo_path":"/r","default_branch":"main","ship_mode":"pr","after_ship":"make"}"#.utf8))
        #expect(p.repoPath == "/r" && p.defaultBranch == "main" && p.shipMode == "pr" && p.afterShip == "make")
        #expect(try Board.decoder.decode(ProjectInfo.self, from: Data(#"{"name":"P"}"#.utf8)).repo == nil)
    }

    @Test func looseEndsDecode() throws {
        let j = #"""
        {"scanned":"2026-12-04T10:00:00Z","unmerged":[{"repo":"r","repo_path":"/r","branch":"proto/a","worktree":"/w","ahead":2,"dirty":true,"age":"3d","key":null,"project":"P"}],
         "merged":[],"doing":[{"key":"K-1","title":"t","session":null,"since":"2d"}]}
        """#
        let l = try Board.decoder.decode(LooseEnds.self, from: Data(j.utf8))
        #expect(l.unmerged.first?.repoPath == "/r" && l.unmerged.first?.dirty == true && l.doing.first?.key == "K-1")
    }

    @Test func aPhaseLogLineLooksLikeAClear() {
        #expect(CombatLog.look("phase").icon == "⚔" && CombatLog.look("phase").tone == .good)
    }
}

struct WorkflowShapesTests {
    private func decode<T: Decodable>(_ json: String) throws -> T { try Board.decoder.decode(T.self, from: Data(json.utf8)) }

    @Test func looseEndsDecodeTheDaemonShape() throws {
        let l: LooseEnds = try decode("""
        {"scanned":"2026-12-04T10:00:00Z","unmerged":[{"repo":"app","repo_path":"/r/app","branch":"feat/A-1-x","worktree":"/w/a","ahead":3,"dirty":true,"age":"12m","key":"A-1","project":"P"}],
         "merged":[{"repo":"app","repo_path":"/r/app","branch":"feat/A-2-y","worktree":null,"ahead":0,"dirty":false,"age":"3d","key":null,"project":"P"}],
         "doing":[{"key":"A-3","title":"t","session":null,"since":"5h"}]}
        """)
        #expect(l.unmerged[0].dirty && l.unmerged[0].repoPath == "/r/app" && l.unmerged[0].age == "12m")
        #expect(l.merged[0].worktree == nil && l.merged[0].key == nil && l.doing[0].since == "5h")
    }

    @Test func whereAndShipFieldsDecode() throws {
        let w: Where = try decode(#"{"key":"A-1","repo_path":"/r","default":"main","branch":"feat/a","worktree":null,"ahead":2,"merged":false,"pr":{"number":14,"state":"OPEN"},"state":"pr_open"}"#)
        #expect(WhereState.of(w) == .prOpen(14))
        let p: ProjectInfo = try decode(#"{"name":"P","repo":"app","repo_path":"/r","default_branch":"main","ship_mode":"pr","after_ship":"make"}"#)
        #expect(p.shipMode == "pr" && p.afterShip == "make" && p.defaultBranch == "main")
        let old: ProjectInfo = try decode(#"{"name":"P"}"#)
        #expect(old.repoPath == nil)
    }
}

struct PhaseNextTests {
    @Test func phasesAdvanceInOrderAndShipIsLast() {
        #expect(Phase.proto.next == .spec && Phase.build.next == .ship && Phase.ship.next == nil)
    }
}

struct PhaseLogTests {
    @Test func aPhaseClearNamesTheMoveAndShowsXPOnlyWhenPaid() throws {
        let paid = SessionLogEntry(role: "phase", text: "plan>build", at: nil, xp: 60)
        let repeatMove = SessionLogEntry(role: "phase", text: "build>plan", at: nil, xp: 0)
        #expect(CombatLog.phaseLine(paid, words: .neon) == "Plan → Build · Phase clear +60 XP")
        #expect(CombatLog.phaseLine(paid, words: .cozy) == "Plan → Bake · Moved on · +60 warmth")
        #expect(CombatLog.phaseLine(repeatMove, words: .neon) == "Build → Plan")
        let decoded = try JSONDecoder().decode(SessionLogEntry.self, from: Data(#"{"role":"phase","text":"plan>build","at":"x","xp":60}"#.utf8))
        #expect(decoded.xp == 60)
    }
}

struct ClearsTests {
    @Test func everyBossWithAGateLeftIsOneClear() {
        #expect(Workflow.clears([.proto, .build, .ship, nil]) == 2)
        #expect(Workflow.clears([]) == 0)
    }
}

struct LooseEndLossTests {
    private func row(ahead: Int, dirty: Bool) throws -> LooseEnds.Row {
        try Board.decoder.decode(LooseEnds.Row.self, from: Data(#"{"repo":"a","repo_path":"/a","branch":"b","worktree":null,"ahead":\#(ahead),"dirty":\#(dirty),"age":"1h","key":null,"project":"P"}"#.utf8))
    }
    @Test func theConfirmationNamesWhatIsLost() throws {
        #expect(try row(ahead: 3, dirty: true).loss == "3 commits and uncommitted changes")
        #expect(try row(ahead: 1, dirty: false).loss == "1 commit")
        #expect(try row(ahead: 0, dirty: true).loss == "uncommitted changes")
    }
}

struct AgeTests {
    @Test func agesReadInTheLargestUnit() {
        let now = Formatting.timestamp("2026-12-04T12:00:00Z")!
        #expect(Formatting.age("2026-12-04T11:48:00Z", now: now) == "12m")
        #expect(Formatting.age("2026-12-04T07:00:00Z", now: now) == "5h")
        #expect(Formatting.age("2026-12-01T12:00:00Z", now: now) == "3d")
    }
}
