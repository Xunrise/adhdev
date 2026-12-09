import Foundation
import Testing
@testable import ADHDevCore

struct SkinTests {
    @Test func everyPhaseAndGateHasALabelInBothSkins() {
        for w in [Wording.neon, .cozy] {
            #expect(Phase.allCases.allSatisfy { !(w.phases[$0] ?? "").isEmpty })
            #expect(Gate.allCases.allSatisfy { !(w.gates[$0] ?? "").isEmpty })
            #expect(w.looseGroups.count == 3)
        }
        #expect(Phase.allCases.map { Wording.cozy.phases[$0]! } == ["Sketch", "Recipe", "Plan", "Bake", "Serve"])
        #expect(Wording.cozy.whereLabel("feat/x", .prOpen(14)) == "feat/x · PR #14 waiting")
        #expect(Wording.neon.whereLabel("feat/x", .ahead(3)) == "feat/x · 3 ahead · not on main")
    }

    @Test func contrastMatchesTheWCAGReferenceValues() {
        #expect(abs(Contrast.ratio("#000000", "#ffffff") - 21) < 0.001)
        #expect(Contrast.ratio("#4A3B32", "#4A3B32") == 1)
        #expect(Contrast.ratio("#ffffff", "#000000") == Contrast.ratio("#000000", "#ffffff"))
        #expect(Contrast.ratio("nope", "#ffffff") == 0)
    }

    /// Oat, paper and the stage floor: every surface text can sit on.
    private static let surfaces = [("oat", CozyHex.bg), ("paper", CozyHex.shade), ("stage", CozyHex.stage)]

    @Test func everyCozyTextTokenReaches4_5OnEverySurface() {
        #expect(CozyHex.textTokens.count == 15)
        for (name, hex) in CozyHex.textTokens {
            for (surface, bg) in Self.surfaces {
                let r = Contrast.ratio(hex, bg)
                #expect(r >= 4.5, Comment(rawValue: "\(name) \(hex) on \(surface): \(r)"))
            }
        }
    }

    /// A pill's text sits on its own colour at 15%, laid over oat, paper or the stage floor.
    @Test func everyCozyPillTextReadsOnItsOwnTintedFill() {
        for (name, text, token) in CozyHex.pills {
            for (surface, bg) in Self.surfaces {
                let r = Contrast.ratio(text, Contrast.blend(token, over: bg, alpha: 0.15))
                #expect(r >= 4.5, Comment(rawValue: "\(name) pill on \(surface): \(r)"))
                #expect(Contrast.ratio(text, bg) >= 4.5)
            }
        }
    }

    @Test func accountColoursAreDarkenedUntilTheyRead() {
        for hex in ["#7DD3FC", "#FDE047", "#4ADE80", "#F472B6", "#FFFFFF"] {
            let out = Contrast.readable(hex, on: CozyHex.stage)
            #expect(Contrast.ratio(out, CozyHex.stage) >= 4.5, Comment(rawValue: "\(hex) -> \(out)"))
        }
        // already dark enough: unchanged
        #expect(Contrast.readable("#4A3B32", on: CozyHex.bg) == "#4A3B32")
        #expect(Contrast.readable("nope", on: CozyHex.bg) == "nope")
    }

    @Test func blendMixesLikeTheEye() {
        #expect(Contrast.blend("#000000", over: "#ffffff", alpha: 0.5) == "#808080")
        #expect(Contrast.blend("#123456", over: "#ffffff", alpha: 1) == "#123456")
    }

    @Test func neonMotionIsTheTunedBehaviour() {
        let m = Motion.neon
        #expect(m.revealRate == Tuning.Battle.revealRate && m.letterGap == Tuning.Battle.letterGap && m.flight == Tuning.Battle.flight)
        #expect(m.hoverLift == Tuning.Juice.hoverLift && m.pressScale == Tuning.Juice.pressScale && m.sparks == Tuning.Juice.sparks)
        #expect(m.needsRepeat == 20)
    }

    @Test func everyPhaseHasItsOwnColourInBothSkins() {
        #expect(CozyHex.phases.count == RouteGroups.phaseOrder.count && Set(CozyHex.phases).count == CozyHex.phases.count)
    }

    @Test func cozyMotionIsSlowAndSoftAndNeonKeepsItsJuice() {
        let c = Motion.cozy, n = Motion.neon
        #expect(c.revealRate == 40 && c.letterGap == 0.06 && c.flight == 1.2 && c.needsRepeat == 45)
        #expect(c.sparks == 0 && !c.needsFlash && !c.shakes && !c.letterPop && c.hearts == 3)
        #expect(c.hoverLift < n.hoverLift && c.pressScale > n.pressScale && c.hoverResponse > n.hoverResponse)
        #expect(n.shakes && n.letterPop && n.needsFlash && n.hearts == 0)
        #expect(n.popLift == Tuning.Juice.popExtraLift && n.popDamping == Tuning.Juice.popDamping && n.pressDamping == Tuning.Juice.pressDamping)
    }

    @Test func manageMotionIsSkinAware() {
        let c = Motion.cozy, n = Motion.neon
        #expect(n.manageResponse == Tuning.Manage.response && n.manageDamping == Tuning.Manage.damping && n.manageGlow)
        #expect(c.manageDamping == 1 && c.manageResponse > n.manageResponse && c.manageStagger > n.manageStagger && !c.manageGlow)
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
            ("manageUnsaved", w.manageUnsaved(3)), ("manageSave", w.manageSave(3)), ("manageWas", w.manageWas("x")),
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

    @Test func aCatKeepsItsCoatAcrossLaunchesAndCatsDiffer() {
        let n = CozyHex.coats.count
        #expect(Coat.index(for: "COCK-139", count: n) == Coat.index(for: "COCK-139", count: n))
        let picks = (100..<130).map { Coat.index(for: "COCK-\($0)", count: n) }
        #expect(picks.allSatisfy { (0..<n).contains($0) })
        #expect(Set(picks).count == n)
        #expect(Coat.index(for: "X", count: 0) == 0)
    }

    @Test func catsShownTogetherNeverShareACoat() {
        let n = CozyHex.coats.count
        for start in stride(from: 100, to: 400, by: 7) {
            let keys = (0..<n).map { "COCK-\(start + $0 * 3)" }
            let coats = keys.map { Coat.index(for: $0, among: keys, count: n) }
            #expect(Set(coats).count == n)
            #expect(Coat.index(for: keys[0], among: keys, count: n) == Coat.index(for: keys[0], among: keys.reversed(), count: n))
        }
        #expect(Coat.index(for: "COCK-1", among: [], count: n) == Coat.index(for: "COCK-1", count: n))
    }
}
