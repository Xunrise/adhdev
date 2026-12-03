import Testing
@testable import ADHDevCore

struct HoldChargeTests {
    let h = HoldCharge()

    @Test func stepsShortenAsItFills() {
        #expect(h.step(progress: 0) == Tuning.Hold.firstStep)
        #expect(abs(h.step(progress: 1) - Tuning.Hold.lastStep) < 1e-9)
        #expect(h.step(progress: 0.5) < h.step(progress: 0.2))
        #expect(h.step(progress: -1) == h.step(progress: 0) && h.step(progress: 2) == h.step(progress: 1))
    }

    @Test func armsAfterAboutTheHoldDuration() {
        var p = 0.0, elapsed = 0.0, steps = 0
        while !h.isArmed(progress: p) {
            elapsed += h.step(progress: p)
            p = h.advance(progress: p)
            steps += 1
        }
        #expect(p == 1)
        #expect(abs(elapsed - Tuning.Hold.duration) < Tuning.Hold.firstStep)
        #expect((6...14).contains(steps))
    }

    @Test func earlyReleaseNopesOnlyWhenChargedAndNotArmed() {
        #expect(!h.nopes(progress: 0.08))
        #expect(h.nopes(progress: 0.2))
        #expect(!h.nopes(progress: 1))
    }

    @Test func grindRisesWithProgress() {
        #expect(h.grindGain(progress: 0) == 0.35)
        #expect(abs(h.grindGain(progress: 1) - 1.0) < 1e-9)
        #expect(abs(h.grindFrequency(progress: 1) - 108) < 1e-9)
    }
}
