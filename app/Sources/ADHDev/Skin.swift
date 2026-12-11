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
    /// The room and the cats' coats (Cozy art; fills only). Neon never reads them.
    var dusk, lamp, rug, blanket: Color
    /// State-pill text (darker than the token on Cozy so it reads on its own tint).
    var pillPrimary, pillWarn, pillDanger, pillMuted: Color
    var coats: [Color]
    var wantsGlow: Color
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
    let id: SkinID
    let ink: Ink
    let motion: Motion
    let colorScheme: ColorScheme
    /// The vocabulary of the skin's game phrases.
    let wording: Wording
    /// Labels that were ALL CAPS: upper in Neon, as written in Cozy. `.textCase(skin.caps)` for views.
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
        let (c, text) = switch pill {
        case .working, .starting: (ink.primary, ink.pillPrimary)
        case .turn: (ink.warn, ink.pillWarn)
        case .needs: (ink.danger, ink.pillDanger)
        case .off: (ink.muted, ink.pillMuted)
        }
        return (c.opacity(0.15), text)
    }

    /// Dimmed text: Neon's opacity as written; Cozy never goes under 0.8, so quiet text still reads on oat.
    func dim(_ opacity: Double) -> Double { id == .cozy ? max(opacity, 0.8) : opacity }

    /// The account's own colour from the board (`#rrggbb`), else the fallback.
    /// On Cozy it is darkened until it reads on the darkest surface (the stage floor).
    func account(_ hex: String?) -> Color {
        guard let hex else { return ink.fallback }
        return Color(hex: id == .cozy ? Contrast.readable(hex, on: CozyHex.stage) : hex) ?? ink.fallback
    }

    func crab(_ look: BossLook) -> Color {
        switch look.crab {
        case .boss: ink.boss
        case .alarm: ink.danger
        case .idle: ink.ash
        }
    }

    /// The cat's natural coat, picked from its ticket key; it does not change with the state.
    func fur(key: String, among keys: [String] = []) -> Color { ink.coats[Coat.index(for: key, among: keys, count: ink.coats.count)] }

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
    static func of(_ id: SkinID) -> Skin { id == .cozy ? cozy : neon }

    /// Today's look, token for token.
    static let neon = Skin(
        id: .neon,
        ink: Ink(
            bg: Color(red: 0.02, green: 0.03, blue: 0.07), stage: Color(red: 0.01, green: 0.01, blue: 0.04),
            ink: .white, shade: .black,
            primary: .cyan, good: .green, xp: .purple, hp: .pink, danger: Color(red: 1, green: 0.25, blue: 0.3),
            warn: Color(red: 1, green: 0.75, blue: 0.2), boss: Color(red: 0.85, green: 0.47, blue: 0.34), heat: .orange,
            gold: .yellow, rest: Color(red: 0.4, green: 0.8, blue: 1),
            muted: .gray, ash: Color(white: 0.5), eye: Color(white: 0.06), mana: Color(red: 0.35, green: 0.6, blue: 1),
            fallback: Color(red: 0.6, green: 0.7, blue: 1),
            dusk: Color(red: 0.01, green: 0.01, blue: 0.04), lamp: .yellow, rug: Color(white: 0.1), blanket: .purple,
            pillPrimary: .cyan, pillWarn: Color(red: 1, green: 0.75, blue: 0.2), pillDanger: Color(red: 1, green: 0.25, blue: 0.3), pillMuted: .gray,
            coats: CozyHex.coats.map(hex), wantsGlow: Color(red: 1, green: 0.25, blue: 0.3),
            postit: Color(red: 1, green: 0.88, blue: 0.4), postitInk: .black,
            phases: [Color(red: 0.35, green: 0.65, blue: 1), Color(red: 0.7, green: 0.5, blue: 1), Color(red: 1, green: 0.75, blue: 0.25),
                     Color(red: 0.3, green: 0.9, blue: 0.5), Color(red: 1, green: 0.4, blue: 0.55)]),
        motion: .neon, colorScheme: .dark, wording: .neon, caps: .uppercase,
        design: { $0 == .title || $0 == .body ? nil : .monospaced },
        radii: { $0 })

    /// Oat, paper and cocoa: light, soft and brown.
    static let cozy = Skin(
        id: .cozy,
        ink: Ink(
            bg: hex(CozyHex.bg), stage: hex(CozyHex.stage), ink: hex(CozyHex.ink), shade: hex(CozyHex.shade),
            primary: hex(CozyHex.primary), good: hex(CozyHex.good), xp: hex(CozyHex.xp), hp: hex(CozyHex.hp),
            danger: hex(CozyHex.danger), warn: hex(CozyHex.warn), boss: hex(CozyHex.boss), heat: hex(CozyHex.heat),
            gold: hex(CozyHex.gold), rest: hex(CozyHex.rest),
            muted: hex(CozyHex.muted), ash: hex(CozyHex.ash), eye: hex(CozyHex.eye), mana: hex(CozyHex.mana),
            fallback: hex(CozyHex.fallback),
            dusk: hex(CozyHex.dusk), lamp: hex(CozyHex.lamp), rug: hex(CozyHex.rug), blanket: hex(CozyHex.blanket),
            pillPrimary: hex(CozyHex.primaryPill), pillWarn: hex(CozyHex.warnPill), pillDanger: hex(CozyHex.dangerPill),
            pillMuted: hex(CozyHex.mutedPill),
            coats: CozyHex.coats.map(hex), wantsGlow: hex(CozyHex.wantsGlow),
            postit: hex(CozyHex.postit), postitInk: hex(CozyHex.ink), phases: CozyHex.phases.map(hex)),
        motion: .cozy, colorScheme: .light, wording: .cozy, caps: nil,
        design: { switch $0 {
        case .numeral, .title: .serif
        case .code: .monospaced
        case .label, .body: .rounded
        } },
        radii: { switch $0 {
        case 8: 16
        case 10: 18
        case 12...14: 20
        case 16: 24
        default: $0
        } })

    private static func hex(_ h: String) -> Color { Color(hex: h) ?? .clear }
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

/// A coloured halo. Neon: today's shadow exactly; Cozy: a soft brown one whatever the colour.
extension View {
    func glow(_ color: Color, _ radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(Glow(color: color, radius: radius, x: x, y: y))
    }
}

private struct Glow: ViewModifier {
    @Environment(\.skin) private var skin
    let color: Color, radius: CGFloat, x: CGFloat, y: CGFloat

    func body(content: Content) -> some View {
        if skin.id == .neon {
            content.shadow(color: color, radius: radius, x: x, y: y)
        } else {
            content.shadow(color: skin.ink.ink.opacity(0.18 * Double(NSColor(color).alphaComponent)), radius: radius / 2, x: x, y: y + 1)
        }
    }
}
