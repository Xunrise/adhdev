import DashCore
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
    static let orange = Color(red: 0.85, green: 0.47, blue: 0.34)

    static func color(_ look: BossLook) -> Color {
        switch look.crab {
        case .orange: orange
        case .red: Neon.red
        case .grey: Color(white: 0.5)
        }
    }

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
}

/// A small crab for the top bar and the task view. Redraws `Tuning.Battle.miniCrabFPS` times a second, and not at
/// all while the window is inactive or the session has nothing to animate (ended, solo).
struct MiniCrab: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage(Prefs.Key.crabs) private var animated = true
    let state: SessionState

    var body: some View {
        let look = BossLook.of(state)
        TimelineView(.animation(minimumInterval: 1 / Tuning.Battle.miniCrabFPS, paused: look.still || !animated || phase != .active)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                var c = CGPoint(x: size.width / 2, y: size.height / 2 + 1)
                if look.shakes { c.x += sin(t * 40) * 1.2 }
                let p = CrabArt.paths(center: c, px: 2, step: Int(t * (look.scurries ? 10 : 3)) % 2 == 0, blink: t.truncatingRemainder(dividingBy: 4) < 0.2)
                let col = CrabArt.color(look)
                ctx.drawLayer { l in l.addFilter(.blur(radius: 3)); l.fill(p.body, with: .color(col)) }
                ctx.fill(p.body, with: .color(col))
                ctx.fill(p.eyes, with: .color(Color(white: 0.06)))
            }
        }
    }
}

extension BossLook.Pill {
    var color: Color {
        switch self {
        case .cyan: .cyan
        case .amber: Neon.amber
        case .red: Neon.red
        case .grey: .gray
        }
    }
}

/// Mana colours from the free fraction.
extension BossBars.ManaLevel {
    var color: Color {
        switch self {
        case .normal: Color(red: 0.35, green: 0.6, blue: 1)
        case .amber: Neon.amber
        case .red: Neon.red
        }
    }
}

/// Boss health is the quest: unchecked objectives.
struct HPBar: View {
    let objectives: Objectives
    var width: CGFloat = 150

    var body: some View {
        let hp = BossBars.hp(objectives)
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [Neon.red, .pink], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * hp).shadow(color: Neon.red, radius: 5)
                    .animation(.spring(response: 0.5, dampingFraction: 0.5), value: hp)
            }
            .frame(width: width, height: 7)
            if width > 60 {
                Text(objectives.total == 0 ? "♥ HP · no objectives yet" : "♥ HP · \(objectives.done)/\(objectives.total) objectives done")
                    .font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(.pink.opacity(0.9))
            }
        }
    }
}

/// Context window as mana: what Claude has left to think with.
struct ManaBar: View {
    let context: Context?
    var width: CGFloat = 150

    var body: some View {
        let free = BossBars.manaFree(context)
        let col = free.map { BossBars.manaLevel(free: $0).color } ?? Color(white: 0.4)
        VStack(spacing: 2) {
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [col.opacity(0.7), col], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * (free ?? 0)).shadow(color: col, radius: 5)
                    .animation(.spring(response: 0.5, dampingFraction: 0.7), value: free)
            }
            .frame(width: width, height: 5)
            if width > 60 {
                Text("🧠 MANA · \(BossBars.manaLabel(context))").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(col.opacity(0.9))
            }
        }
    }
}
