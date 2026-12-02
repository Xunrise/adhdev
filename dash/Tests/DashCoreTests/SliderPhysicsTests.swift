import Testing
@testable import DashCore

struct SliderPhysicsTests {
    let s = SliderPhysics()

    @Test func barelyMovesBeforeStick() {
        #expect(s.hasBrokenLoose(raw: 44) == false)
        #expect(s.hasBrokenLoose(raw: 45))
        #expect(s.progress(raw: 44) < 0.05)
        for raw in stride(from: 0.0, through: 44, by: 4) { #expect(!s.commits(progress: s.progress(raw: raw))) }
    }

    @Test func commitsAroundOneSeventyRaw() {
        #expect(!s.commits(progress: s.progress(raw: 169)))
        #expect(s.commits(progress: s.progress(raw: 170)))
        #expect(s.target(raw: 10_000) <= s.travel)
        #expect(s.target(raw: -20) == 0)
    }

    @Test func detentsFollowProgress() {
        #expect(s.detent(raw: 0) == 0)
        #expect(s.detent(raw: 170) == 7)  // committed, last tick not yet reached
        #expect(s.detent(raw: 10_000) == 7 || s.detent(raw: 10_000) == 8)
        var last = 0
        for raw in stride(from: 0.0, through: 400, by: 5) {
            let d = s.detent(raw: raw)
            #expect(d >= last && d <= Tuning.Slider.detents)
            last = d
        }
    }

    @Test func earlyReleaseNopesOnlyWhenPulledAndNotCommitted() {
        #expect(!s.nopes(progress: 0.08))
        #expect(s.nopes(progress: 0.2))
        #expect(!s.nopes(progress: 0.95))
    }

    @Test func grindRisesWithProgress() {
        #expect(s.grindGain(progress: 0) == 0.35)
        #expect(abs(s.grindGain(progress: 1) - 1.0) < 1e-9)
        #expect(abs(s.grindFrequency(progress: 1) - 108) < 1e-9)
    }
}
