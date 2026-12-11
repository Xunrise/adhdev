import AppKit
import ADHDevCore
import SwiftUI

/// The colour tokens of a skin. Views never name a colour; they read `skin.ink`.
struct Ink {
    /// Window background, the battle stage, text, and what sits on a bright fill.
    var bg, stage, ink, shade: Color
    /// Brand and meaning: action, success, xp, health, trouble, caution, the boss, heat, reward, breaks.
    var primary, good, xp, hp, danger, warn, boss, heat, gold, rest: Color
    /// Quiet text, dimmed shapes, the crab's eyes, the mana bar, and an account without a colour.
    var muted, ash, eye, mana, fallback: Color
    /// A post-it's yellow; text on it is `postitInk`.
    var postit, postitInk: Color
    /// The ticket phases on the route canvas, in order: fills and stripes, never text.
    var phases: [Color]
}

/// What a font is for. The skin decides the design; the call site only says the role.
enum FontRole {
    /// Big numbers (monospaced, 18 pt and up).
    case numeral
    /// A key or code: monospaced in every skin.
    case code
    /// Small caps-style labels and other monospaced text.
    case label
    /// Headings (not monospaced, 17 pt and up).
    case title
    /// Everything else.
    case body
}

struct Skin {
    let ink: Ink
    let motion: Motion
    let colorScheme: ColorScheme
    /// The vocabulary of the game phrases.
    let wording: Wording
    /// Labels that were ALL CAPS. `.textCase(skin.caps)` for views.
    let caps: Text.Case?
    private let design: (FontRole) -> Font.Design?
    private let radii: (CGFloat) -> CGFloat

    func font(_ role: FontRole, _ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: design(role))
    }

    /// `caps` for text that is drawn rather than laid out (Canvas, string concatenation).
    func cased(_ s: String) -> String { caps == .uppercase ? s.uppercased() : s }

    /// A corner radius of the design, mapped to the skin's roundness.
    func r(_ radius: CGFloat) -> CGFloat { radii(radius) }

    /// A state pill's background and text.
    func tone(_ pill: BossLook.Pill) -> (fill: Color, text: Color) {
        let c = switch pill {
        case .working, .starting: ink.primary
        case .turn: ink.warn
        case .needs: ink.danger
        case .off: ink.muted
        }
        return (c.opacity(0.15), c)
    }

    /// Dimmed text: the opacity as written.
    func dim(_ opacity: Double) -> Double { opacity }

    /// The account's own colour from the board (`#rrggbb`), else the fallback.
    func account(_ hex: String?) -> Color { hex.flatMap(Color.init(hex:)) ?? ink.fallback }

    func crab(_ look: BossLook) -> Color {
        switch look.crab {
        case .boss: ink.boss
        case .alarm: ink.danger
        case .idle: ink.ash
        }
    }

    func mana(_ level: BossBars.ManaLevel) -> Color {
        switch level {
        case .normal: ink.mana
        case .low: ink.warn
        case .critical: ink.danger
        }
    }

    func log(_ tone: CombatLog.Tone) -> Color {
        switch tone {
        case .you: ink.primary
        case .say: ink.ink
        case .ask: ink.boss
        case .quiet: ink.ash
        case .warn: ink.warn
        case .error: ink.danger
        case .good: ink.good
        }
    }

    func combo(_ tint: ComboGauge.Tint) -> Color {
        switch tint {
        case .calm: ink.primary
        case .warm: ink.gold
        case .hot: ink.heat
        case .blazing: ink.hp
        }
    }

    func timer(_ tone: FocusTimer.Tone) -> Color {
        switch tone {
        case .rest: ink.rest
        case .warning: ink.heat
        case .focus: ink.good
        }
    }

    /// Priority P0...P3.
    func priority(_ p: Int) -> Color { [ink.danger, ink.heat, ink.primary, ink.muted][min(3, max(0, p))] }
}

extension Skin {
    /// Today's look, token for token.
    static let neon = Skin(
        ink: Ink(
            bg: Color(red: 0.02, green: 0.03, blue: 0.07), stage: Color(red: 0.01, green: 0.01, blue: 0.04),
            ink: .white, shade: .black,
            primary: .cyan, good: .green, xp: .purple, hp: .pink, danger: Color(red: 1, green: 0.25, blue: 0.3),
            warn: Color(red: 1, green: 0.75, blue: 0.2), boss: Color(red: 0.85, green: 0.47, blue: 0.34), heat: .orange,
            gold: .yellow, rest: Color(red: 0.4, green: 0.8, blue: 1),
            muted: .gray, ash: Color(white: 0.5), eye: Color(white: 0.06), mana: Color(red: 0.35, green: 0.6, blue: 1),
            fallback: Color(red: 0.6, green: 0.7, blue: 1),
            postit: Color(red: 1, green: 0.88, blue: 0.4), postitInk: .black,
            phases: [Color(red: 0.35, green: 0.65, blue: 1), Color(red: 0.7, green: 0.5, blue: 1), Color(red: 1, green: 0.75, blue: 0.25),
                     Color(red: 0.3, green: 0.9, blue: 0.5), Color(red: 1, green: 0.4, blue: 0.55)]),
        motion: .neon, colorScheme: .dark, wording: .neon, caps: .uppercase,
        design: { $0 == .title || $0 == .body ? nil : .monospaced },
        radii: { $0 })

}

extension Color {
    init?(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

extension EnvironmentValues {
    @Entry var skin = Skin.neon
}

/// A coloured halo.
extension View {
    func glow(_ color: Color, _ radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(Glow(color: color, radius: radius, x: x, y: y))
    }
}

private struct Glow: ViewModifier {
    let color: Color, radius: CGFloat, x: CGFloat, y: CGFloat

    func body(content: Content) -> some View {
        content.shadow(color: color, radius: radius, x: x, y: y)
    }
}
