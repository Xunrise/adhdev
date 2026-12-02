import Foundation

/// The looks the dashboard can wear. Chosen in `Prefs` (`Prefs.Key.skin`); the views resolve it to a `Skin`.
public enum SkinID: String, CaseIterable, Sendable {
    case neon, cozy
}

/// The per-skin juice numbers. Neon is built from `Tuning`, so the tuned behaviour stays pinned by `TuningTests`.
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

    public static let neon = Motion(
        revealRate: Tuning.Battle.revealRate, flight: Tuning.Battle.flight, letterGap: Tuning.Battle.letterGap,
        hoverResponse: Tuning.Juice.hoverResponse, hoverDamping: Tuning.Juice.hoverDamping, hoverLift: Tuning.Juice.hoverLift,
        pressScale: Tuning.Juice.pressScale, sparks: Tuning.Juice.sparks, needsRepeat: 20)
}

/// The Cozy palette as `#rrggbb`, so contrast is testable without SwiftUI. `Skin.cozy` turns these into colours.
public enum CozyHex {
    public static let bg = "#F6EFE4"
    public static let stage = "#EFE5D6"
    public static let ink = "#4A3B32"
    public static let shade = "#FBF7F0"
    /// Text-safe; `primaryFill` is for fills.
    public static let primary = "#A65A3F"
    public static let primaryFill = "#C9785B"
    public static let good = "#4F6E4A"
    public static let xp = "#7B6A9E"
    public static let hp = "#B5636E"
    public static let danger = "#A94F5A"
    public static let warn = "#8A6A1C"
    public static let boss = "#B0643F"
    public static let heat = "#B0643F"
    public static let gold = "#8A6A1C"
    public static let rest = "#5E7F5A"
    public static let muted = "#7A6D63"
    public static let ash = "#9A8C80"
    public static let eye = "#2E241F"
    public static let mana = "#5B7FA8"
    public static let fallback = "#8E7DB3"
}

/// WCAG 2.x contrast.
public enum Contrast {
    /// Relative luminance of a `#rrggbb` colour; nil when it does not parse.
    public static func luminance(_ hex: String) -> Double? {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        func lin(_ c: UInt32) -> Double {
            let s = Double(c) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(v >> 16 & 255) + 0.7152 * lin(v >> 8 & 255) + 0.0722 * lin(v & 255)
    }

    /// 1...21; 0 when either colour does not parse.
    public static func ratio(_ a: String, _ b: String) -> Double {
        guard let x = luminance(a), let y = luminance(b) else { return 0 }
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
