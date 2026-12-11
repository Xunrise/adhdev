import CoreGraphics
import Testing
@testable import ADHDevCore

private extension CGRect {
    /// Sharing an edge is not overlapping (cells touch; floating point must not matter).
    func overlaps(_ o: CGRect) -> Bool { insetBy(dx: 1e-6, dy: 1e-6).intersects(o) }
}

struct StageLayoutTests {
    let times = stride(from: 0.0, through: Tuning.Stage.swayPeriod * 3, by: 0.1).map { $0 }

    @Test func modeFollowsTheWidth() {
        #expect(StageLayout.mode(width: 220) == .strip && StageLayout.mode(width: 221) == .row)
    }

    @Test func everyFootprintStaysInsideTheStageThroughTheSway() {
        for w in stride(from: 300.0, through: 2400, by: 100) {
            for h in stride(from: 400.0, through: 1300, by: 100) {
                let size = CGSize(width: w, height: h), stage = CGRect(origin: .zero, size: size)
                for n in 1...6 {
                    let slots = StageLayout.slots(size: size, count: n)
                    #expect(slots.count == n)
                    for s in slots {
                        for t in times {
                            let f = StageLayout.footprint(of: s, at: t)
                            #expect(stage.contains(f), "\(size) n=\(n) slot \(s.index) t=\(t): \(f)")
                        }
                    }
                }
            }
        }
    }

    @Test func bossesNeverOverlapEachOther() {
        for w in stride(from: 300.0, through: 1600, by: 100) {
            for n in 2...6 {
                let size = CGSize(width: w, height: 700)
                let slots = StageLayout.slots(size: size, count: n)
                for t in times {
                    let f = slots.map { StageLayout.footprint(of: $0, at: t) }
                    for i in 0..<n { for j in (i + 1)..<n { #expect(!f[i].overlaps(f[j]), "\(w) n=\(n) t=\(t) \(i)/\(j)") } }
                }
            }
        }
    }

    @Test func stripSlotsAreStackedCentredAndApart() {
        for w in stride(from: 120.0, through: 220, by: 20) {
            for h in stride(from: 400.0, through: 1300, by: 150) {
                let size = CGSize(width: w, height: h), stage = CGRect(origin: .zero, size: size)
                for n in 1...6 {
                    let slots = StageLayout.slots(size: size, count: n)
                    #expect(slots.allSatisfy { $0.center.x == w / 2 })
                    #expect(zip(slots, slots.dropFirst()).allSatisfy { $0.center.y < $1.center.y })
                    for t in times {
                        let f = slots.map { StageLayout.footprint(of: $0, at: t) }
                        #expect(f.allSatisfy { stage.contains($0) }, "\(size) n=\(n) t=\(t)")
                        #expect(zip(f, f.dropFirst()).allSatisfy { !$0.overlaps($1) }, "\(size) n=\(n) t=\(t)")
                    }
                }
            }
        }
    }

    @Test func theMinimumStageHasRoomForFiveBosses() {
        // 1100x720: 260 side column and 440 reader leave about 360x500 of stage.
        let size = CGSize(width: 360, height: 500)
        for n in 1...5 {
            let slots = StageLayout.slots(size: size, count: n)
            #expect(slots.allSatisfy { $0.scale >= 0.5 }, "n=\(n): \(slots.map(\.scale))")
        }
        #expect(StageLayout.slots(size: size, count: 1)[0].scale == 1)
    }

    @Test func swayIsBoundedAndSlowAndTheSlotsDiffer() {
        let s = StageLayout.slots(size: CGSize(width: 1200, height: 800), count: 3)
        #expect(s.allSatisfy { $0.swayX == 18 && $0.swayY == 10 })
        #expect(Set(s.map(\.phase)).count == 3)
        #expect(StageLayout.center(of: s[0], at: 0) == StageLayout.center(of: s[0], at: Tuning.Stage.swayPeriod * 0 + 0))
        let a = StageLayout.center(of: s[0], at: 0), b = StageLayout.center(of: s[0], at: Tuning.Stage.swayPeriod)
        #expect(abs(a.x - b.x) < 1e-9)  // x repeats every period
    }

    @Test func pickingUsesTheDrawnPositionAndScale() {
        let slots = StageLayout.slots(size: CGSize(width: 1200, height: 800), count: 3)
        for s in slots {
            for t in [0.0, 1.7] { #expect(StageLayout.pick(StageLayout.center(of: s, at: t), slots: slots, at: t) == s.index) }
        }
        #expect(StageLayout.pick(CGPoint(x: -500, y: -500), slots: slots, at: 0) == nil)
        let small = StageLayout.slots(size: CGSize(width: 360, height: 500), count: 5)
        let c = StageLayout.center(of: small[0], at: 0)
        #expect(StageLayout.pick(CGPoint(x: c.x + Tuning.Battle.pickRadius * small[0].scale + 1, y: c.y), slots: [small[0]], at: 0) == nil)
        #expect(StageLayout.slots(size: CGSize(width: 500, height: 500), count: 0).isEmpty)
    }
}
