import Foundation

/// The juice numbers. Neon is built from `Tuning`, so the tuned behaviour stays pinned by `TuningTests`.
public struct Motion: Equatable, Sendable {
    /// Dialogue typewriter, characters per second.
    public var revealRate: Double
    /// A letter's flight, and the gap between two letters of a volley.
    public var flight: Double
    public var letterGap: Double
    public var hoverResponse: Double
    public var hoverDamping: Double
    public var hoverLift: Double
    public var pressScale: Double
    /// Sparks in a button's burst.
    public var sparks: Int
    /// A boss that needs you replays its sound this often.
    public var needsRepeat: TimeInterval
    /// The screen edge flashes when a boss starts needing you (as it does on an error).
    public var needsFlash = true
    /// Pop and press springs of the buttons.
    public var popLift: Double
    public var popDamping: Double
    public var pressDamping: Double
    /// The screen shakes when something lands, errors or a boss falls.
    public var shakes = true
    /// Typed letters pop in at 130%.
    public var letterPop = true
    /// The Manage overlay's spring, the gap between its columns, and Neon's one border glow.
    public var manageResponse = Tuning.Manage.response
    public var manageDamping = Tuning.Manage.damping
    public var manageStagger = Tuning.Manage.stagger
    public var manageGlow = true

    public static let neon = Motion(
        revealRate: Tuning.Battle.revealRate, flight: Tuning.Battle.flight, letterGap: Tuning.Battle.letterGap,
        hoverResponse: Tuning.Juice.hoverResponse, hoverDamping: Tuning.Juice.hoverDamping, hoverLift: Tuning.Juice.hoverLift,
        pressScale: Tuning.Juice.pressScale, sparks: Tuning.Juice.sparks, needsRepeat: 20,
        popLift: Tuning.Juice.popExtraLift, popDamping: Tuning.Juice.popDamping, pressDamping: Tuning.Juice.pressDamping)
}
