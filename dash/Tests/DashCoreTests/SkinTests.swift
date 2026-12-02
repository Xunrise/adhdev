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
}
