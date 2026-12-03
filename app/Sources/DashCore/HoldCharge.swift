import Foundation

/// The hold-to-release maths, free of views: the charge advances in steps that shorten as it fills, each one a
/// haptic tick and a rising sound; full means armed, and only a release while armed fires.
public struct HoldCharge: Equatable, Sendable {
    public init() {}

    private typealias T = Tuning.Hold

    /// Seconds until the next step at `progress` (0...1): `firstStep` at empty, `lastStep` at full.
    public func step(progress: Double) -> Double {
        T.firstStep - (T.firstStep - T.lastStep) * min(max(progress, 0), 1)
    }

    /// Progress after one step taken at `progress`; it covers that step's share of `duration`, capped at 1.
    public func advance(progress: Double) -> Double { min(1, progress + step(progress: progress) / T.duration) }

    public func isArmed(progress: Double) -> Bool { progress >= 1 }

    /// Released before armed, but far enough along that the "nope" sound plays.
    public func nopes(progress: Double) -> Bool { !isArmed(progress: progress) && progress > T.nopeAbove }

    public func grindGain(progress: Double) -> Double { T.grindGainBase + T.grindGainSlope * progress }
    public func grindFrequency(progress: Double) -> Double { T.grindFreqBase + T.grindFreqSlope * progress }
}
