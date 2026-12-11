import Foundation
import Testing
@testable import ADHDevCore

struct SkinTests {
    @Test func everyPhaseAndGateHasALabel() {
        let w = Wording.neon
        #expect(Phase.allCases.allSatisfy { !(w.phases[$0] ?? "").isEmpty })
        #expect(Gate.allCases.allSatisfy { !(w.gates[$0] ?? "").isEmpty })
        #expect(w.looseGroups.count == 3)
        #expect(w.whereLabel("feat/x", .ahead(3)) == "feat/x · 3 ahead · not on main")
    }

    @Test func neonMotionIsTheTunedBehaviour() {
        let m = Motion.neon
        #expect(m.revealRate == Tuning.Battle.revealRate && m.letterGap == Tuning.Battle.letterGap && m.flight == Tuning.Battle.flight)
        #expect(m.hoverLift == Tuning.Juice.hoverLift && m.pressScale == Tuning.Juice.pressScale && m.sparks == Tuning.Juice.sparks)
        #expect(m.needsRepeat == 20)
        #expect(m.shakes && m.letterPop && m.needsFlash)
        #expect(m.popLift == Tuning.Juice.popExtraLift && m.popDamping == Tuning.Juice.popDamping && m.pressDamping == Tuning.Juice.pressDamping)
    }

    @Test func manageMotionIsTheTunedBehaviour() {
        let n = Motion.neon
        #expect(n.manageResponse == Tuning.Manage.response && n.manageDamping == Tuning.Manage.damping && n.manageGlow)
    }

    @Test func everyStateHasALabel() {
        let states: [SessionState] = [.starting, .working, .turn, .needs, .ended, .solo, .none, .other("x")]
        for s in states { #expect(!Wording.neon.state(s).isEmpty) }
    }

    @Test func neonKeepsTheArcadeVocabulary() {
        #expect(Wording.neon.state(.needs) == "Needs you")
        #expect(Wording.neon.xpAmount(5) == "5 XP")
    }
}
