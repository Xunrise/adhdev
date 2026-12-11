import ADHDevCore
import SwiftUI

/// The Claude Code crab as pixel art, shared by the battle bosses and the top-bar fight cards.
enum CrabArt {
    static let rows: [String] = [
        "..##########..",
        "..##########..",
        "..###.##.###..",
        "..###.##.###..",
        "##############",
        "##############",
        "..##########..",
    ]
    /// Body and eye paths centred on `c`; legs alternate with `step`, `blink` closes the eyes.
    static func paths(center c: CGPoint, px: CGFloat, step: Bool, blink: Bool) -> (body: Path, eyes: Path) {
        let cols = rows[0].count
        let origin = CGPoint(x: c.x - CGFloat(cols) * px / 2, y: c.y - CGFloat(rows.count + 2) * px / 2)
        var body = Path(), eyes = Path()
        for (r, row) in rows.enumerated() {
            for (ci, ch) in row.enumerated() {
                let rect = CGRect(x: origin.x + CGFloat(ci) * px, y: origin.y + CGFloat(r) * px, width: px + 0.5, height: px + 0.5)
                if ch == "#" { body.addRect(rect) }
                if ch == "." && (r == 2 || r == 3) && (ci == 5 || ci == 8) {
                    if blink && r == 2 { body.addRect(rect) } else { eyes.addRect(rect) }
                }
            }
        }
        let legCols = step ? [3, 5, 8, 10] : [2, 4, 9, 11]
        for (i, lc) in legCols.enumerated() {
            let lift: CGFloat = (i % 2 == 0) == step ? 0 : -px / 4
            body.addRect(CGRect(x: origin.x + CGFloat(lc) * px, y: origin.y + CGFloat(rows.count) * px + lift, width: px, height: px * 2))
        }
        return (body, eyes)
    }

    /// The crab in the form of its workflow phase; nil (and Build) is today's crab. `mini` draws only the colour, dash
    /// and crown changes. `glow` is the blur radius of the halo (Proto has none).
    static func draw(_ l: inout GraphicsContext, skin: Skin, col: Color, flash: Bool = false, center: CGPoint, px: CGFloat, step: Bool, blink: Bool,
                     phase: Phase?, mini: Bool = false, glow: CGFloat, glowAlpha: Double = 1) {
        let ink = skin.ink
        var c = center
        if mini, phase == .ship { c.y += 1.5 }   // room for the crown
        let p = paths(center: c, px: px, step: step, blink: blink)
        let o = CGPoint(x: c.x - CGFloat(rows[0].count) * px / 2, y: c.y - CGFloat(rows.count + 2) * px / 2)
        func solid(_ tone: Color) {
            l.drawLayer { g in g.addFilter(.blur(radius: glow)); g.fill(p.body, with: .color(tone.opacity(glowAlpha))) }
            l.fill(p.body, with: .color(tone))
        }
        switch phase {
        case .proto:
            l.stroke(p.body, with: .color(col), style: StrokeStyle(lineWidth: mini ? 0.8 : 1.5, dash: mini ? [1.2, 0.8] : [3, 2.5]))
        case .spec:
            solid(col)
            if !mini {   // a scroll at the left claw
                l.fill(Path(CGRect(x: o.x - 2.6 * px, y: o.y + 3 * px, width: 2 * px, height: 3.5 * px)), with: .color(ink.ink))
                for y in [3.0, 6.0] { l.fill(Path(CGRect(x: o.x - 2.9 * px, y: o.y + y * px, width: 2.6 * px, height: 0.5 * px)), with: .color(ink.muted)) }
                for y in [4.0, 4.8, 5.6] { l.fill(Path(CGRect(x: o.x - 2.2 * px, y: o.y + y * px, width: 1.2 * px, height: 0.25 * px)), with: .color(ink.muted)) }
            }
        case .plan:
            solid(flash ? col : ink.xp)
            if !mini {   // grid plating, clipped to the body
                var g = l
                g.clip(to: p.body)
                var grid = Path()
                for x in [5.0, 9.0] { grid.addRect(CGRect(x: o.x + x * px - 0.5, y: o.y, width: 1, height: 9 * px)) }
                grid.addRect(CGRect(x: o.x, y: o.y + 3.6 * px, width: 14 * px, height: 1))
                g.fill(grid, with: .color(ink.stage.opacity(0.55)))
            }
        case .ship:
            let gold = flash ? col : ink.gold
            solid(gold)
            var crown = Path()   // five rectangles: three points and the two dips between them, all standing on one row
            let x0 = c.x - 2.5 * px, y0 = o.y - 2.4 * px
            for i in 0..<5 { crown.addRect(CGRect(x: x0 + CGFloat(i) * px, y: i % 2 == 0 ? y0 : y0 + px, width: px, height: i % 2 == 0 ? 2 * px : px)) }
            l.fill(crown, with: .color(gold))
        case .build, nil:
            solid(col)
        }
        l.fill(p.eyes, with: .color(ink.eye))
    }
}

/// The boss as drawn: the pixel crab. One entry for the stage and the mini versions.
enum BossArt {
    /// Battle size, around the origin of the boss's footprint. `flash` whitens the crab for a frame; `fade` is its defeat fade.
    static func draw(_ ctx: inout GraphicsContext, skin: Skin, look: BossLook, t: Double, flash: Bool = false, fade: Double = 1, phase: Phase? = nil) {
        let phase = override(phase)
        var l = ctx
        l.opacity = fade
        CrabArt.draw(&l, skin: skin, col: flash ? skin.ink.ink : skin.crab(look), flash: flash, center: .zero, px: 7,
                     step: Int(t * (look.scurries ? 10 : 3)) % 2 == 0, blink: t.truncatingRemainder(dividingBy: 4) < 0.12,
                     phase: phase, glow: 18, glowAlpha: 0.9)
    }

    /// Top bar and task view: a crab of 2 pt pixels.
    static func drawMini(_ ctx: inout GraphicsContext, _ size: CGSize, skin: Skin, look: BossLook, t: Double, phase: Phase? = nil) {
        let phase = override(phase)
        var c = CGPoint(x: size.width / 2, y: size.height / 2 + 1)
        if look.shakes { c.x += sin(t * 40) * 1.2 }
        CrabArt.draw(&ctx, skin: skin, col: skin.crab(look), center: c, px: 2, step: Int(t * (look.scurries ? 10 : 3)) % 2 == 0,
                     blink: t.truncatingRemainder(dividingBy: 4) < 0.2, phase: phase, mini: true, glow: 3)
    }

    /// Debug builds: `ADHDEV_PHASE` forces a form on every boss, to look at them without a workflow ticket.
    private static func override(_ phase: Phase?) -> Phase? {
#if DEBUG
        phase ?? DebugHooks.phase
#else
        phase
#endif
    }
}

/// A small boss for the top bar and the task view. Redraws `Tuning.Battle.miniCrabFPS`
/// times a second, and not at all while the window is inactive or the session has nothing to animate (ended, solo).
struct MiniBoss: View {
    @Environment(\.skin) private var skin
    @Environment(\.scenePhase) private var scene
    @AppStorage(Prefs.Key.crabs) private var animated = true
    let state: SessionState
    var phase: Phase? = nil

    var body: some View {
        let look = BossLook.of(state)
        TimelineView(.animation(minimumInterval: 1 / Tuning.Battle.miniCrabFPS, paused: look.still || !animated || scene != .active)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in BossArt.drawMini(&ctx, size, skin: skin, look: look, t: t, phase: phase) }
        }
    }
}

/// Boss health is the quest: unchecked objectives.
struct HPBar: View {
    @Environment(\.skin) private var skin
    let objectives: Objectives
    var width: CGFloat = 150

    var body: some View {
        let hp = BossBars.hp(objectives)
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                Capsule().fill(skin.ink.ink.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [skin.ink.danger, skin.ink.hp], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * hp).glow(skin.ink.danger, 5)
                    .animation(.spring(response: 0.5, dampingFraction: 0.5), value: hp)
            }
            .frame(width: width, height: 7)
            if width > 60 {
                Text(objectives.total == 0 ? skin.wording.hpNone : skin.wording.hpProgress(objectives.done, objectives.total))
                    .font(skin.font(.label, 8, .bold)).foregroundColor(skin.ink.hp.opacity(0.9))
            }
        }
    }
}

/// Context window as mana: what Claude has left to think with.
struct ManaBar: View {
    @Environment(\.skin) private var skin
    let context: Context?
    var width: CGFloat = 150

    var body: some View {
        let free = BossBars.manaFree(context)
        let col = free.map { skin.mana(BossBars.manaLevel(free: $0)) } ?? skin.ink.ash
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                Capsule().fill(skin.ink.ink.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [col.opacity(0.7), col], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * (free ?? 0)).glow(col, 5)
                    .animation(.spring(response: 0.5, dampingFraction: 0.7), value: free)
            }
            .frame(width: width, height: 5)
            if width > 60 {
                Text(skin.wording.manaBar(BossBars.manaLabel(context))).font(skin.font(.label, 8, .bold)).foregroundColor(col.opacity(0.9))
            }
        }
    }
}
