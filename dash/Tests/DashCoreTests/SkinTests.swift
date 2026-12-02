import Foundation
import Testing
@testable import DashCore

struct SkinTests {
    @Test func contrastMatchesTheWCAGReferenceValues() {
        #expect(abs(Contrast.ratio("#000000", "#ffffff") - 21) < 0.001)
        #expect(Contrast.ratio("#4A3B32", "#4A3B32") == 1)
        #expect(Contrast.ratio("#ffffff", "#000000") == Contrast.ratio("#000000", "#ffffff"))
        #expect(Contrast.ratio("nope", "#ffffff") == 0)
    }

    @Test func cozyInkIsReadableOnTheBackgroundAndPrimaryOnPaper() {
        #expect(Contrast.ratio(CozyHex.ink, CozyHex.bg) >= 4.5)
        #expect(Contrast.ratio(CozyHex.primary, CozyHex.shade) >= 4.5)
    }

    @Test func neonMotionIsTheTunedBehaviour() {
        let m = Motion.neon
        #expect(m.revealRate == Tuning.Battle.revealRate && m.letterGap == Tuning.Battle.letterGap && m.flight == Tuning.Battle.flight)
        #expect(m.hoverLift == Tuning.Juice.hoverLift && m.pressScale == Tuning.Juice.pressScale && m.sparks == Tuning.Juice.sparks)
        #expect(m.needsRepeat == 20)
    }

    /// Every phrase of a table, parameterised ones called with sample arguments.
    private func phrases(_ w: Wording) -> [(String, String)] {
        var out = Mirror(reflecting: w).children.compactMap { c in (c.value as? String).map { (c.label ?? "?", $0) } }
        out += [
            ("xpAmount", w.xpAmount(7)), ("prepXp", w.prepXp(7)), ("xpOf", w.xpOf(7, 9)), ("hpProgress", w.hpProgress(1, 2)),
            ("manaBar", w.manaBar("x")), ("replyHint", w.replyHint("x")), ("prepNote", w.prepNote(7)),
            ("lineupTitle", w.lineupTitle(1)), ("lineupTitles", w.lineupTitle(2)),
            ("estimateBase", w.estimateBase(1, 2, 3, 4)), ("estimateMultipliers", w.estimateMultipliers("1.50", 3)),
            ("estimateTotal", w.estimateTotal(1, 2)), ("acceptQuests", w.acceptQuests(2)), ("oneRound", w.oneRound(3)),
            ("breakAndPrep", w.breakAndPrep(5)), ("breakMinutes", w.breakMinutes(5)),
            ("startWill", w.startWill(2, 1, 25)), ("wholeLineup", w.wholeLineup(3)), ("defeatedCount", w.defeatedCount(1, 3)),
        ]
        out += SoundGroup.allCases.map { ("soundGroup.\($0)", w.soundGroup($0)) }
        out += SoundID.allCases.map { ("sound.\($0)", w.sound($0)) }
        return out
    }

    @Test func cozyShoutsNothing() {
        let all = phrases(.cozy)
        #expect(all.count > 60)
        // An ALL CAPS word of two letters or more, unless it is a ticket key (WIS-1).
        let shout = #"\b[A-Z]{2,}\b(?!-\d)"#
        for (name, text) in all where text.range(of: shout, options: .regularExpression) != nil {
            Issue.record("Wording.cozy.\(name) shouts: \(text)")
        }
    }

    @Test func everyStateHasALabelInBothSkins() {
        let states: [SessionState] = [.starting, .working, .turn, .needs, .ended, .solo, .none, .other("x")]
        for w in [Wording.neon, .cozy] {
            for s in states { #expect(!w.state(s).isEmpty) }
        }
        #expect(Set(states.map(Wording.cozy.state)).count > 5)
    }

    @Test func neonKeepsTheArcadeVocabulary() {
        #expect(Wording.neon.state(.needs) == "Needs you")
        #expect(Wording.neon.xpAmount(5) == "5 XP")
        #expect(Wording.cozy.state(.needs) == "Wants you")
        #expect(Wording.cozy.combo == "Purr streak")
    }
}
