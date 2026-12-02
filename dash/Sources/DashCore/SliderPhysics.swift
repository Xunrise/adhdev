import Foundation

/// The slide-to-complete maths, free of views: raw drag distance -> effective -> knob target -> detent -> commit.
public struct SliderPhysics: Equatable, Sendable {
    public init() {}

    public var travel: Double { Tuning.Slider.travel }

    /// Static friction: the first `stick` points barely move the knob, then it breaks loose.
    public func effective(raw: Double) -> Double {
        let raw = max(0, raw)
        let t = Tuning.Slider.self
        return raw < t.stick ? raw * t.stickFriction : t.stick * t.stickFriction + (raw - t.stick)
    }

    /// Knob offset in points, 0...travel, with resistance growing toward the end.
    public func target(raw: Double) -> Double {
        travel * (1 - exp(-effective(raw: raw) / (travel * Tuning.Slider.resistance)))
    }

    public func progress(raw: Double) -> Double { target(raw: raw) / travel }

    public func hasBrokenLoose(raw: Double) -> Bool { raw >= Tuning.Slider.stick }

    public func detent(raw: Double) -> Int { Int(progress(raw: raw) * Double(Tuning.Slider.detents)) }

    /// Releasing at this progress locks the slider and completes.
    public func commits(progress: Double) -> Bool { progress >= Tuning.Slider.commitAt }

    /// Released without committing, but far enough along that the "nope" sound plays.
    public func nopes(progress: Double) -> Bool { !commits(progress: progress) && progress > Tuning.Slider.nopeAbove }

    public func grindGain(progress: Double) -> Double { Tuning.Slider.grindGainBase + Tuning.Slider.grindGainSlope * progress }
    public func grindFrequency(progress: Double) -> Double { Tuning.Slider.grindFreqBase + Tuning.Slider.grindFreqSlope * progress }
}
