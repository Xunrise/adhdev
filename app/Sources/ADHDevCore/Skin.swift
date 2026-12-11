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
    /// Pop and press springs of the buttons.
    public var popLift: Double
    public var popDamping: Double
    public var pressDamping: Double
    /// The screen shakes when something lands, errors or a boss falls.
    public var shakes = true
    /// Typed letters pop in at 130%.
    public var letterPop = true
    /// Hearts floating up when a message lands.
    public var hearts = 0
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

    public static let cozy = Motion(
        revealRate: Tuning.Cozy.revealRate, flight: Tuning.Cozy.flight, letterGap: Tuning.Cozy.letterGap,
        hoverResponse: Tuning.Cozy.hoverResponse, hoverDamping: Tuning.Cozy.hoverDamping, hoverLift: Tuning.Cozy.hoverLift,
        pressScale: Tuning.Cozy.pressScale, sparks: 0, needsRepeat: Tuning.Cozy.needsRepeat, needsFlash: false,
        popLift: Tuning.Cozy.popLift, popDamping: Tuning.Cozy.popDamping, pressDamping: Tuning.Cozy.pressDamping,
        shakes: false, letterPop: false, hearts: Tuning.Cozy.hearts,
        manageResponse: Tuning.Cozy.manageResponse, manageDamping: Tuning.Cozy.manageDamping,
        manageStagger: Tuning.Cozy.manageStagger, manageGlow: false)
}

/// The Cozy palette as `#rrggbb`, so contrast is testable without SwiftUI. `Skin.cozy` turns these into colours.
/// Every text token reaches 4.5:1 on oat (`bg`), paper (`shade`) and the stage floor; the pastel fills are for shapes.
public enum CozyHex {
    public static let bg = "#F6EFE4"
    public static let stage = "#EFE5D6"
    public static let ink = "#4A3B32"
    public static let shade = "#FBF7F0"
    /// Blanket rules.
    public static let rule = "#E3D6C3"
    /// Text-safe; `primaryFill` is for fills.
    public static let primary = "#985239"
    public static let primaryFill = "#C9785B"
    public static let good = "#4F6E4A"
    public static let xp = "#6D5E8C"
    public static let hp = "#96525B"
    public static let danger = "#A04B55"
    public static let warn = "#7E6119"
    public static let boss = "#955435"
    public static let heat = "#955435"
    public static let gold = "#7E6119"
    public static let rest = "#506D4D"
    public static let muted = "#6F635A"
    public static let ash = "#6E645C"
    public static let eye = "#2E241F"
    public static let mana = "#4A6889"
    public static let fallback = "#6B5E88"
    /// Night elements: the window, and the pastel coats and room (fills only, never text).
    public static let dusk = "#3B3046"
    public static let lamp = "#F2C879"
    /// The ticket phases on the route canvas, in order (prototype, requirements, plan, build, ship): stripes and fills.
    public static let phases = ["#5B8DB8", "#8A6FB0", "#C9923F", "#4F9A6A", "#C0605F"]
    /// The post-it: fill only; its text is `ink` on it.
    public static let postit = "#F6DF8E"
    public static let rug = "#DDBFA3"
    public static let blanket = "#B9A5D6"
    /// Natural coats: ginger, cream, grey, fawn. A cat keeps its coat in every state; the pill and pose show the state.
    public static let coats = ["#E8A57A", "#F3E3CC", "#B9B2B8", "#D9B48F"]
    /// The cushion glow under a cat that wants you.
    public static let wantsGlow = "#E3A1A9"

    /// State-pill text: the token darkened so it also reads on its own 15% tint. (text, fill token).
    public static let primaryPill = "#884933"
    public static let warnPill = "#705616"
    public static let dangerPill = "#8E424B"
    public static let mutedPill = "#635950"
    public static let pills: [(String, String, String)] = [
        ("primary", primaryPill, primary), ("warn", warnPill, warn), ("danger", dangerPill, danger), ("muted", mutedPill, muted),
    ]

    /// Every colour that can carry text.
    public static let textTokens: [(String, String)] = [
        ("ink", ink), ("primary", primary), ("good", good), ("xp", xp), ("hp", hp), ("danger", danger), ("warn", warn),
        ("boss", boss), ("heat", heat), ("gold", gold), ("rest", rest), ("muted", muted), ("ash", ash), ("mana", mana),
        ("fallback", fallback),
    ]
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

    /// `hex` darkened step by step until it reaches `minimum` against `background`: a board account's own colour,
    /// chosen for a dark screen, made readable on oat.
    public static func readable(_ hex: String, on background: String, minimum: Double = 4.5) -> String {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return hex }
        var k = 1.0
        while k > 0.05 {
            let c = String(format: "#%02X%02X%02X", Int(Double(v >> 16 & 255) * k), Int(Double(v >> 8 & 255) * k), Int(Double(v & 255) * k))
            if ratio(c, background) >= minimum { return c }
            k -= 0.02
        }
        return "#000000"
    }

    /// 1...21; 0 when either colour does not parse.
    public static func ratio(_ a: String, _ b: String) -> Double {
        guard let x = luminance(a), let y = luminance(b) else { return 0 }
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// `top` laid over `base` at `alpha`: a translucent fill as the eye sees it.
    public static func blend(_ top: String, over base: String, alpha: Double) -> String {
        func rgb(_ h: String) -> [Double] {
            let v = UInt32(h.dropFirst(), radix: 16) ?? 0
            return [Double(v >> 16 & 255), Double(v >> 8 & 255), Double(v & 255)]
        }
        let c = zip(rgb(top), rgb(base)).map { Int(($0 * alpha + $1 * (1 - alpha)).rounded()) }
        return String(format: "#%02X%02X%02X", c[0], c[1], c[2])
    }
}

/// Which coat a cat wears: a stable pick from its ticket key, so the same ticket is always the same cat.
public enum Coat {
    /// FNV-1a over the key's UTF-8 bytes (Swift's `hashValue` changes per launch).
    public static func index(for key: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return Int(h % UInt64(count))
    }

    /// The coat of `key` among the cats shown together: each takes its preferred coat unless one already sorted
    /// before it has it, then the next free one, so up to `count` cats never share a coat. Without others, the
    /// preferred coat.
    public static func index(for key: String, among keys: [String], count: Int) -> Int {
        guard count > 0, keys.contains(key) else { return index(for: key, count: count) }
        var used = Set<Int>()
        for k in Set(keys).sorted() {
            var i = index(for: k, count: count)
            if used.count < count { while used.contains(i) { i = (i + 1) % count } }
            if k == key { return i }
            used.insert(i)
        }
        return index(for: key, count: count)
    }
}
