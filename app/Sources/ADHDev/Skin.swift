import AppKit
import ADHDevCore
import SwiftUI

/// The app's one look: the design-system tokens (Claude Design, project/tokens.json) the vision prototype was drawn
/// with. Names follow the token names. Views name no colour, font design or size token of their own: they read
/// `Skin.<token>` (pinned by `SkinLintTests`); the layout numbers live in `Tuning.Look` (pinned by `TuningTests`).
enum Skin {
    // MARK: Colour

    static let bg = Color(hex: 0x05080f)
    static let win = Color(hex: 0x070b14)
    static let bar = Color(hex: 0x03030a)
    static let card = Color(hex: 0x0b111d)
    static let cardSelected = Color(hex: 0x0f1a2b)
    static let cardRaised = Color(hex: 0x13203a)
    static let line = Color(hex: 0x1a2233)
    static let lineStrong = Color(hex: 0x2a3550)
    static let ink = Color(hex: 0xe6e9ef)
    static let soft = Color(hex: 0xc7ccd6)
    static let dim = Color(hex: 0x8e8e93)
    static let faint = Color(hex: 0x5b6577)
    static let ghost = Color(hex: 0x3a4256)
    static let blue = Color(hex: 0x64d2ff)
    static let purple = Color(hex: 0xbf5af2)
    static let green = Color(hex: 0x30d158)
    static let red = Color(hex: 0xff4050)
    static let amber = Color(hex: 0xffbf33)
    static let jira = Color(hex: 0x4c9aff)
    static let selection = blue.opacity(0x2e / 255)
    static let focusTint = blue.opacity(0x14 / 255)
    static let onAccent = Color(hex: 0x04101a)
    static let noteInk = Color(hex: 0xf2d58a)
    static let clueTint = amber.opacity(0x12 / 255)
    static let hud = Color(hex: 0x1c202a).opacity(0xdb / 255)
    /// Behind a HUD: the window dimmed.
    static let scrim = Color(hex: 0x03050a).opacity(0xb8 / 255)
    /// Behind the ⌃Tab panel, which sits over the code you are leaving: the window dimmed less.
    static let scrimLight = Color(hex: 0x03050a).opacity(0.55)

    /// File-type tints in the file tree.
    static let tintSwift = Color(hex: 0xf0814f)
    static let tintRust = Color(hex: 0xdea584)
    static let tintScript = Color(hex: 0xe8c547)
    static let tintWeb = Color(hex: 0x6fa8dc)
    static let tintImage = Color(hex: 0xb48ead)
    /// A hairline on a HUD, and a chip's fill.
    static let hairline = Color(hex: 0xffffff).opacity(0.1)
    static let chipFill = Color(hex: 0xffffff).opacity(0.05)
    static let tileSelected = Color(hex: 0xffffff).opacity(0x12 / 255)
    static let shadow = Color(hex: 0x000000)

    // MARK: Type

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
    static let code = mono(12.5)
    static let codeSm = mono(11.5)
    static let minimap = mono(9.5)
    static let ui = sans(12)
    static let caption = sans(11.5)
    static let micro = sans(10.5)
    static let heading = sans(13, .semibold)
    /// The same faces for AppKit text (the editor and its gutter).
    static func nsSans(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
    static func nsMono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .monospacedSystemFont(ofSize: size, weight: weight) }
    static let codeNS = nsMono(12.5)

    // MARK: Layout

    static let topbarH = CGFloat(Tuning.Look.topbarH)
    static let hintbarH = CGFloat(Tuning.Look.hintbarH)
    static let roleBandH = CGFloat(Tuning.Look.roleBandH)
    static let codeLineH = CGFloat(Tuning.Look.codeLineH)
    /// The advance of one character in `code`, for the caret.
    static let codeCharW: CGFloat = ("M" as NSString).size(withAttributes: [.font: codeNS]).width
    static let gutterW = CGFloat(Tuning.Look.gutterW)
    static let editorW = CGFloat(Tuning.Look.editorW)
    static let fileTreeW = CGFloat(Tuning.Look.fileTreeW)
    static let minimapW = CGFloat(Tuning.Look.minimapW)

    // MARK: Radius

    static let radiusXs: CGFloat = 4
    static let radiusLg: CGFloat = 10
    static let radiusXl: CGFloat = 12
    static let radius2xl: CGFloat = 14
    static let radiusHud: CGFloat = 22

    static let opacityIrrelevant = 0.28
    static let opacityDead = 0.55

    // MARK: What the screens say with colour

    static let colorScheme = ColorScheme.dark
    static let wording = Wording.neon
    static let motion = Motion.neon
    /// The ticket phases on the route canvas, in order: fills and stripes, never text.
    static let phases: [Color] = [blue, purple, amber, green, red]

    /// A state pill's background and text.
    static func tone(_ pill: BossLook.Pill) -> (fill: Color, text: Color) {
        let c = switch pill {
        case .working, .starting: blue
        case .turn: amber
        case .needs: red
        case .off: dim
        }
        return (c.opacity(0.15), c)
    }

    /// The account's own colour from the board (`#rrggbb`), else Jira blue.
    static func account(_ hex: String?) -> Color { hex.flatMap(Color.init(hex:)) ?? jira }

    static func crab(_ look: BossLook) -> Color {
        switch look.crab {
        case .boss: amber
        case .alarm: red
        case .idle: faint
        }
    }

    static func mana(_ level: BossBars.ManaLevel) -> Color {
        switch level {
        case .normal: jira
        case .low: amber
        case .critical: red
        }
    }

    static func log(_ tone: CombatLog.Tone) -> Color {
        switch tone {
        case .you: blue
        case .say: ink
        case .ask: amber
        case .quiet: faint
        case .warn: amber
        case .error: red
        case .good: green
        }
    }

    static func combo(_ tint: ComboGauge.Tint) -> Color {
        switch tint {
        case .calm: blue
        case .warm, .hot: amber
        case .blazing: red
        }
    }

    static func timer(_ tone: FocusTimer.Tone) -> Color {
        switch tone {
        case .rest: blue
        case .warning: amber
        case .focus: green
        }
    }

    /// A syntax token's colour, as the prototype paints code: keywords purple, strings green, comments dim,
    /// attributes and macros amber, the rest ink.
    static func token(_ kind: Syntax.TokenKind) -> Color {
        switch kind {
        case .keyword: purple
        case .string: green
        case .comment: dim
        case .macro, .attribute: amber
        case .function, .type, .number, .lifetime: ink
        }
    }

    /// An SF Symbol and tint by file kind, for the lists that name files (spots, the tree).
    static func fileIcon(_ path: String) -> (symbol: String, tint: Color) {
        let name = (path as NSString).lastPathComponent.lowercased()
        switch (name as NSString).pathExtension {
        case "swift": return ("swift", Color(hex: 0xf0814f))
        case "rs": return ("gearshape.2", Color(hex: 0xdea584))
        case "ts", "tsx", "js", "jsx", "mjs": return ("curlybraces", Color(hex: 0xe8c547))
        case "py": return ("chevron.left.forwardslash.chevron.right", Color(hex: 0x6fa8dc))
        case "json", "toml", "yml", "yaml", "plist", "lock": return ("slider.horizontal.3", soft)
        case "md", "txt": return ("doc.text", soft)
        case "sh", "zsh": return ("terminal", green)
        case "html", "css": return ("globe", Color(hex: 0x6fa8dc))
        case "png", "jpg", "svg", "icns": return ("photo", Color(hex: 0xb48ead))
        case "sql": return ("cylinder", Color(hex: 0x6fa8dc))
        default: return (name.hasPrefix(".") ? "eye.slash" : "doc", dim)
        }
    }

    /// Priority P0...P3.
    static func priority(_ p: Int) -> Color { [red, amber, blue, dim][min(3, max(0, p))] }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }

    /// `#rrggbb` from the board (an account's colour); nil when it is not one.
    init?(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(hex: v)
    }
}

/// A coloured halo.
extension View {
    func glow(_ color: Color, _ radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) -> some View {
        shadow(color: color, radius: radius, x: x, y: y)
    }
}
