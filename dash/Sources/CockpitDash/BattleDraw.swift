import DashCore
import SwiftUI

private typealias B = Tuning.Battle

/// One boss as the Canvas needs it this frame.
struct BattleBoss {
    let key: String
    let title: String
    let face: Face
    let look: BossLook
    let objectives: Objectives
    var hp: Double { BossBars.hp(objectives) }
    let manaFree: Double?
    let manaLevel: BossBars.ManaLevel
}

extension Battle {
    /// Everything that moves, in one Canvas. The starfield and the SwiftUI overlays are separate layers.
    func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ now: Date, skin: Skin, bosses: [BattleBoss], target: String?, typedLines: Int) {
        self.size = size
        self.skin = skin
        let dt = min(0.1, now.timeIntervalSince(lastFrame))
        lastFrame = now
        let t = now.timeIntervalSinceReferenceDate
        let w = size.width, h = size.height

        for (i, boss) in bosses.enumerated() {
            let k = boss.key
            var a = anim[k] ?? Anim()
            let lane = w / CGFloat(bosses.count)
            var c = CGPoint(x: lane * (CGFloat(i) + 0.5) + sin(t * 0.55 + Double(i) * 2.1) * lane * 0.25, y: h * 0.26 + sin(t * 1.2 + Double(i)) * 10)
            if boss.look.shakes { c.x += sin(t * 45) * 3 }
            a.pos = c
            let ease = min(1, dt * 8)
            a.hp += (boss.hp - a.hp) * ease
            a.mana += ((boss.manaFree ?? 0) - a.mana) * ease
            anim[k] = a

            let col = skin.crab(boss.look)
            let dead = a.victoryAt.map { now.timeIntervalSince($0) } ?? -1
            if dead < 0.6 {
                let flash = now.timeIntervalSince(a.hitAt) < 0.1
                let p = CrabArt.paths(center: c, px: 8, step: Int(t * (boss.look.scurries ? 10 : 3)) % 2 == 0, blink: t.truncatingRemainder(dividingBy: 4) < 0.12)
                ctx.opacity = dead < 0 ? 1 : 1 - dead / 0.6
                ctx.drawLayer { l in l.addFilter(.blur(radius: 18)); l.fill(p.body, with: .color((flash ? skin.ink.ink : col).opacity(0.9))) }
                ctx.fill(p.body, with: .color(flash ? skin.ink.ink : col))
                ctx.fill(p.eyes, with: .color(skin.ink.eye))
                ctx.opacity = 1
                hud(&ctx, boss, a, c, on: k == target)
            }
            if k == target, dead < 0 { reticle(&ctx, c, t) }
            if let at = attacks[k] { attackOrb(&ctx, at: now.timeIntervalSince(at), from: c, to: k == target ? CGPoint(x: w / 2, y: h * 0.52) : CGPoint(x: c.x, y: c.y + 120), color: col) }
            if k != target, let at = attacks[k], now.timeIntervalSince(at) < 4 { bubble(&ctx, Dialogue.bubble(boss.face), at: CGPoint(x: c.x, y: c.y + 120), color: col) }
            if dead >= 0 { defeated(&ctx, c, dead, col) }
        }

        // the player's ship sits above the (possibly multi-line) input
        let ship = CGPoint(x: w / 2, y: h - 128 - CGFloat(max(1, typedLines) - 1) * Self.lineH + sin(t * 3) * 4)
        var tri = Path()
        tri.move(to: CGPoint(x: ship.x, y: ship.y - 14)); tri.addLine(to: CGPoint(x: ship.x - 11, y: ship.y + 9)); tri.addLine(to: CGPoint(x: ship.x + 11, y: ship.y + 9)); tri.closeSubpath()
        ctx.drawLayer { l in l.addFilter(.blur(radius: 8)); l.fill(tri, with: .color(skin.ink.primary)) }
        ctx.fill(tri, with: .color(skin.ink.primary))

        projectiles(&ctx, now, bosses)
        effects(&ctx, now)
    }

    // MARK: pieces

    private func text(_ s: String, _ size: CGFloat, _ weight: Font.Weight = .bold, _ color: Color, role: FontRole = .label) -> Text {
        Text(s).font(skin.font(role, size, weight)).foregroundColor(color)
    }

    private func bar(_ ctx: inout GraphicsContext, _ rect: CGRect, fraction: Double, colors: [Color], glow: Color) {
        ctx.fill(Path(roundedRect: rect, cornerRadius: rect.height / 2), with: .color(skin.ink.ink.opacity(0.08)))
        guard fraction > 0.001 else { return }
        let fill = CGRect(x: rect.minX, y: rect.minY, width: rect.width * fraction, height: rect.height)
        ctx.fill(Path(roundedRect: fill.insetBy(dx: -1.5, dy: -1.5), cornerRadius: rect.height), with: .color(glow.opacity(0.25)))
        ctx.fill(Path(roundedRect: fill, cornerRadius: rect.height / 2), with: .linearGradient(Gradient(colors: colors), startPoint: fill.origin, endPoint: CGPoint(x: fill.maxX, y: fill.minY)))
    }

    /// Name, state, HP, mana and the working status, riding above the boss.
    private func hud(_ ctx: inout GraphicsContext, _ boss: BattleBoss, _ a: Anim, _ c: CGPoint, on: Bool) {
        ctx.opacity = on ? 1 : 0.6
        defer { ctx.opacity = 1 }
        let x = c.x, y = c.y - 122, bw = 160.0
        let pill = skin.tone(boss.look.pill)
        let name = ctx.resolve(text(boss.key, 11, .black, skin.ink.ink, role: .code))
        let label = ctx.resolve(text(skin.cased(skin.wording.state(boss.face.state)), 9, .heavy, pill.text))
        let (ns, ls) = (name.measure(in: CGSize(width: 300, height: 30)), label.measure(in: CGSize(width: 300, height: 30)))
        let total = ns.width + 6 + ls.width + 10
        ctx.draw(name, at: CGPoint(x: x - total / 2, y: y + 8), anchor: .leading)
        let pillRect = CGRect(x: x - total / 2 + ns.width + 6, y: y + 8 - ls.height / 2 - 1, width: ls.width + 10, height: ls.height + 2)
        ctx.fill(Path(roundedRect: pillRect, cornerRadius: pillRect.height / 2), with: .color(pill.fill))
        ctx.draw(label, at: CGPoint(x: pillRect.midX, y: pillRect.midY))

        bar(&ctx, CGRect(x: x - bw / 2, y: y + 20, width: bw, height: 7), fraction: a.hp, colors: [skin.ink.danger, skin.ink.hp], glow: skin.ink.danger)
        let o = boss.objectives
        ctx.draw(text(o.total == 0 ? skin.wording.hpNone : skin.wording.hpProgress(o.done, o.total), 8, .bold, skin.ink.hp.opacity(0.9)), at: CGPoint(x: x, y: y + 33))
        let mc = skin.mana(boss.manaLevel)
        bar(&ctx, CGRect(x: x - bw / 2, y: y + 42, width: bw, height: 5), fraction: a.mana, colors: [mc.opacity(0.7), mc], glow: mc)
        ctx.draw(text(skin.wording.manaBar(BossBars.manaLabel(boss.face.context)), 8, .bold, mc.opacity(0.9)), at: CGPoint(x: x, y: y + 55))
        if boss.face.state == .working, let s = boss.face.status {
            ctx.draw(text("⟳ " + String(s.prefix(40)), 10, .semibold, skin.ink.primary), at: CGPoint(x: x, y: y + 69))
        } else {
            ctx.opacity *= 0.5
            ctx.draw(Text(String(boss.title.prefix(40))).font(skin.font(.body, 9)).foregroundColor(skin.ink.ink), at: CGPoint(x: x, y: y + 69))
        }
    }

    private func reticle(_ ctx: inout GraphicsContext, _ c: CGPoint, _ t: Double) {
        let r: CGFloat = 78 + sin(t * 4) * 4
        let spin = Angle.radians(t * 0.8)
        for i in 0..<4 {
            let a = spin + .degrees(Double(i) * 90)
            var p = Path()
            p.addArc(center: c, radius: r, startAngle: a - .degrees(18), endAngle: a + .degrees(18), clockwise: false)
            ctx.stroke(p, with: .color(skin.ink.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    private func attackOrb(_ ctx: inout GraphicsContext, at age: Double, from c: CGPoint, to end: CGPoint, color: Color) {
        guard age < 0.4 else { return }
        let kk = min(1, age / B.orbFlight)
        let p = CGPoint(x: c.x + (end.x - c.x) * kk, y: c.y + (end.y - c.y) * kk * kk)
        let orb = Path(ellipseIn: CGRect(x: p.x - 13, y: p.y - 13, width: 26, height: 26))
        ctx.drawLayer { l in l.addFilter(.blur(radius: 12)); l.fill(orb, with: .color(color)) }
        ctx.fill(orb, with: .color(skin.ink.ink))
    }

    private func bubble(_ ctx: inout GraphicsContext, _ s: String, at p: CGPoint, color: Color) {
        let resolved = ctx.resolve(text(String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(42)), 10, .semibold, skin.ink.ink))
        let m = resolved.measure(in: CGSize(width: 400, height: 30))
        let r = CGRect(x: p.x - m.width / 2 - 8, y: p.y - m.height / 2 - 5, width: m.width + 16, height: m.height + 10)
        ctx.fill(Path(roundedRect: r, cornerRadius: skin.r(4)), with: .color(skin.ink.shade.opacity(0.85)))
        ctx.stroke(Path(roundedRect: r, cornerRadius: skin.r(4)), with: .color(color), lineWidth: 2)
        ctx.draw(resolved, at: p)
    }

    private func defeated(_ ctx: inout GraphicsContext, _ c: CGPoint, _ dead: Double, _ col: Color) {
        for j in 0..<3 {
            let kk = max(0, dead - Double(j) * 0.15)
            let r = kk * 600
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(col.opacity(max(0, 1 - kk / 1.2))), lineWidth: 6)
        }
        ctx.draw(Text(skin.cased(skin.wording.defeated)).font(skin.font(.numeral, 40, .black)).foregroundColor(skin.ink.ink.opacity(min(1, dead * 2) * max(0, 2.2 - dead))), at: CGPoint(x: c.x, y: c.y + 20))
    }

    /// Homing letters: each flies from its place in the input to the target on an arc, with a short trail.
    private func projectiles(_ ctx: inout GraphicsContext, _ now: Date, _ bosses: [BattleBoss]) {
        var keep: [Shot] = []
        for s in shots {
            guard let goal = anim[s.target]?.pos else { continue }
            let k = (now.timeIntervalSince(s.fired) - s.delay) / B.flight
            if k < 0 {
                keep.append(s)
                ctx.draw(Text(String(s.ch)).font(skin.font(.numeral, 22, .black)).foregroundColor(skin.ink.ink), at: s.start)
                continue
            }
            if k >= 1 {
                anim[s.target]?.hitAt = now
                if let look = bosses.first(where: { $0.key == s.target })?.look { burst(goal, skin.crab(look), 7) }
                continue
            }
            keep.append(s)
            let path = { (k: Double) -> CGPoint in
                let e = k * k * (3 - 2 * k)
                return CGPoint(x: s.start.x + (goal.x - s.start.x) * e + sin(k * .pi) * 60 * s.side, y: s.start.y + (goal.y - s.start.y) * e)
            }
            let p = path(k)
            let glyph = Text(String(s.ch)).font(skin.font(.numeral, 22 - 8 * k, .black))
            ctx.drawLayer { l in l.addFilter(.blur(radius: 6)); l.draw(glyph.foregroundColor(skin.ink.primary), at: p) }
            for j in 1...4 {
                let tp = path(max(0, k - Double(j) * 0.04))
                ctx.fill(Path(ellipseIn: CGRect(x: tp.x - 2, y: tp.y - 2, width: 4, height: 4)), with: .color(skin.ink.primary.opacity(0.5 - Double(j) * 0.1)))
            }
            ctx.draw(glyph.foregroundColor(skin.ink.ink), at: p)
        }
        shots = keep
    }

    /// Sparks and the floating "SENT" / "⚙ tool" pops.
    private func effects(_ ctx: inout GraphicsContext, _ now: Date) {
        sparks.removeAll { now.timeIntervalSince($0.born) > 0.7 }
        for s in sparks {
            let a = CGFloat(now.timeIntervalSince(s.born))
            let p = CGPoint(x: s.p.x + s.v.dx * a, y: s.p.y + s.v.dy * a + 260 * a * a)
            let r = 3 * (1 - a / 0.7)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(s.color.opacity(Double(1 - a / 0.7))))
        }
        pops.removeAll { now.timeIntervalSince($0.born) > 1.4 }
        for pop in pops {
            guard let c = anim[pop.target]?.pos else { continue }
            let a = now.timeIntervalSince(pop.born)
            let tool = pop.text.hasPrefix("⚙")
            ctx.draw(Text(pop.text).font(skin.font(.numeral, tool ? 12 : 22 + 8 * (1 - a), .black)).foregroundColor(pop.color.opacity(max(0, 1 - a / 1.4))),
                     at: CGPoint(x: c.x + (tool ? -90 : 80), y: c.y - (tool ? -40 : 30) - a * 50))
        }
    }
}
