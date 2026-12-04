import ADHDevCore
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
    let phase: Phase?
    let pr: Int?
    /// Shipped by PR and waiting for the merge: faded, and nothing left to do.
    var fleeing: Bool { Workflow.fleeing(phase: phase, pr: pr) }
}

extension Battle {
    /// The stage: bosses, their HUDs, the reticle, the orb, bubbles, the defeat burst and the Neon ship. Letters,
    /// sparks and pops are drawn by `drawFX` on the full-screen overlay.
    func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ now: Date, skin: Skin, bosses: [BattleBoss], target: String?) {
        self.size = size
        self.skin = skin
        let dt = min(0.1, now.timeIntervalSince(lastFrame))
        lastFrame = now
        let t = now.timeIntervalSinceReferenceDate
        let w = size.width, h = size.height
        slots = StageLayout.slots(size: size, count: bosses.count, avoidWindow: skin.id != .neon)
        order = bosses.map(\.key)
        let hovered = hover.flatMap { StageLayout.pick($0, slots: slots, at: t) }.flatMap { bosses.indices.contains($0) ? bosses[$0].key : nil }
        #if DEBUG
        let forced = forceHover
        #else
        let forced: String? = nil
        #endif

        for (i, boss) in bosses.enumerated() {
            let k = boss.key
            let slot = slots[i], s = slot.scale
            var a = anim[k] ?? Anim()
            var c = StageLayout.center(of: slot, at: t)
            if boss.look.shakes { c.x += sin(t * 45) * 3 * s }
            a.pos = c
            a.look = boss.look
            let ease = min(1, dt * 8)
            a.hp += (boss.hp - a.hp) * ease
            a.mana += ((boss.manaFree ?? 0) - a.mana) * ease
            let wantHUD = k == hovered || k == forced
            a.hud = min(1, max(0, a.hud + (wantHUD ? 1 : -1) * dt / B.hudFade))
            let wantEar = k == target && now.timeIntervalSince(lastTyped) < Tuning.Cozy.earTurnHold
            a.ear += ((wantEar ? 1 : 0) - a.ear) * min(1, dt * 10)
            anim[k] = a
            let cozy = skin.id == .cozy

            let col = skin.crab(boss.look)
            let dead = a.victoryAt.map { now.timeIntervalSince($0) } ?? -1
            if cozy || dead < 0.6 {
                var l = ctx
                if boss.fleeing { l.opacity = 0.4 }
                l.translateBy(x: c.x, y: c.y)
                l.scaleBy(x: s, y: s)
                let flash = !cozy && now.timeIntervalSince(a.hitAt) < 0.1
                var pose = CatPose(t: t, earTurn: a.ear)
                pose.landed = a.landedAt.map { now.timeIntervalSince($0) } ?? 9
                pose.swish = attacks[k].map { max(0, 1 - now.timeIntervalSince($0) / 1.2) } ?? 0
                pose.tuck = cozy && dead >= 0 ? min(1, dead / Tuning.Cozy.tuckDuration) : 0
                BossArt.draw(&l, skin: skin, key: k, among: bosses.map(\.key), look: boss.look, pose: pose, flash: flash, fade: dead < 0 ? 1 : 1 - dead / 0.6, phase: boss.phase)
                if k == target, dead < 0 { reticle(&l, t) }
                hud(&l, boss, a, on: k == target)
            }
            let below = CGPoint(x: c.x, y: c.y + 85 * s)
            if !cozy, let at = attacks[k] { attackOrb(&ctx, at: now.timeIntervalSince(at), from: c, to: below, color: col) }
            if k != target, let at = attacks[k], now.timeIntervalSince(at) < 4 { bubble(&ctx, Dialogue.bubble(boss.face), at: CGPoint(x: c.x, y: c.y + 80 * s), color: col) }
            if dead >= 0 { cozy ? tuckedIn(&ctx, c, dead, boss) : defeated(&ctx, c, dead, col) }
        }

        // the player's ship rides the bottom of the stage; letters launch from the input past it
        guard skin.id == .neon else { return }
        let ship = CGPoint(x: w / 2, y: h - 24 + sin(t * 3) * 3)
        var tri = Path()
        tri.move(to: CGPoint(x: ship.x, y: ship.y - 14)); tri.addLine(to: CGPoint(x: ship.x - 11, y: ship.y + 9)); tri.addLine(to: CGPoint(x: ship.x + 11, y: ship.y + 9)); tri.closeSubpath()
        ctx.drawLayer { l in l.addFilter(.blur(radius: 8)); l.fill(tri, with: .color(skin.ink.primary)) }
        ctx.fill(tri, with: .color(skin.ink.primary))
    }

    /// Letters in flight, sparks and pops, in fight coordinates, on top of every column.
    func drawFX(_ ctx: inout GraphicsContext, _ size: CGSize, _ now: Date, skin: Skin) {
        self.skin = skin
        projectiles(&ctx, now)
        effects(&ctx, now)
    }

    /// Where the crab's centre sits in its footprint: the name row above it, the bars below.
    static let crabY: CGFloat = 0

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

    /// Name and state always; the bars and the status line fade in with `a.hud`. Drawn in the boss's own scaled
    /// space: its footprint is `Tuning.Stage.footprintWidth` by `footprintHeight` around the origin.
    private func hud(_ ctx: inout GraphicsContext, _ boss: BattleBoss, _ a: Anim, on: Bool) {
        ctx.opacity = on ? 1 : skin.dim(0.6)
        let y = -66.0, bw = 110.0
        let pill = skin.tone(boss.look.pill)
        let name = ctx.resolve(text(boss.key, 11, .black, skin.ink.ink, role: .code))
        let label = ctx.resolve(text(skin.cased(boss.fleeing ? "\(skin.wording.fleeing) · PR #\(boss.pr ?? 0)" : skin.wording.state(boss.face.state)), 9, .heavy, pill.text))
        let (ns, ls) = (name.measure(in: CGSize(width: 300, height: 30)), label.measure(in: CGSize(width: 300, height: 30)))
        let total = ns.width + 6 + ls.width + 10
        ctx.draw(name, at: CGPoint(x: -total / 2, y: y), anchor: .leading)
        let pillRect = CGRect(x: -total / 2 + ns.width + 6, y: y - ls.height / 2 - 1, width: ls.width + 10, height: ls.height + 2)
        ctx.fill(Path(roundedRect: pillRect, cornerRadius: pillRect.height / 2), with: .color(pill.fill))
        ctx.draw(label, at: CGPoint(x: pillRect.midX, y: pillRect.midY))

        if let phase = boss.phase, let at = Phase.allCases.firstIndex(of: phase) {
            let step = 9.0, label = ctx.resolve(text("\(skin.wording.phases[phase] ?? "") · \(at + 1)/\(Phase.allCases.count)", 9, .heavy, skin.ink.primary))
            let ls = label.measure(in: CGSize(width: 300, height: 30)), pips = step * Double(Phase.allCases.count)
            let x0 = -(pips + 4 + ls.width) / 2, py = y - 16
            for i in Phase.allCases.indices {
                let r = CGRect(x: x0 + Double(i) * step, y: py - 3, width: 6, height: 6)
                if i < at { ctx.fill(Path(ellipseIn: r), with: .color(skin.ink.good)) }
                else if i == at { ctx.fill(Path(ellipseIn: r), with: .color(skin.ink.primary)) }
                else { ctx.stroke(Path(ellipseIn: r.insetBy(dx: 0.5, dy: 0.5)), with: .color(skin.ink.ink.opacity(0.4)), lineWidth: 1) }
            }
            ctx.draw(label, at: CGPoint(x: x0 + pips + 4, y: py), anchor: .leading)
        }
        guard a.hud > 0.01 else { ctx.opacity = 1; return }
        ctx.opacity = a.hud * 0.85
        let back = CGRect(x: -bw / 2 - 8, y: 34, width: bw + 16, height: 40)
        ctx.fill(Path(roundedRect: back, cornerRadius: skin.r(6)), with: .color(skin.ink.shade))
        ctx.opacity = a.hud * 0.85
        ctx.fill(Path(roundedRect: CGRect(x: -bw / 2 - 8, y: y + 8, width: bw + 16, height: 12), cornerRadius: skin.r(4)), with: .color(skin.ink.shade))
        ctx.opacity = a.hud
        if boss.face.state == .working, let st = boss.face.status {
            ctx.draw(text("⟳ " + String(st.prefix(26)), 9, .semibold, skin.ink.primary), at: CGPoint(x: 0, y: y + 14))
        } else {
            ctx.draw(Text(String(boss.title.prefix(26))).font(skin.font(.body, 9)).foregroundColor(skin.ink.ink.opacity(skin.dim(0.7))), at: CGPoint(x: 0, y: y + 14))
        }
        bar(&ctx, CGRect(x: -bw / 2, y: 40, width: bw, height: 6), fraction: a.hp, colors: [skin.ink.danger, skin.ink.hp], glow: skin.ink.danger)
        let o = boss.objectives
        ctx.draw(text(o.total == 0 ? skin.wording.hpNone : skin.wording.hpProgress(o.done, o.total), 8, .bold, skin.ink.hp.opacity(0.9)), at: CGPoint(x: 0, y: 51))
        let mc = skin.mana(boss.manaLevel)
        bar(&ctx, CGRect(x: -bw / 2, y: 57, width: bw, height: 4), fraction: a.mana, colors: [mc.opacity(0.7), mc], glow: mc)
        ctx.draw(text(skin.wording.manaBar(BossBars.manaLabel(boss.face.context)), 8, .bold, mc.opacity(0.9)), at: CGPoint(x: 0, y: 67))
        ctx.opacity = 1
    }

    private func reticle(_ ctx: inout GraphicsContext, _ t: Double) {
        let c = CGPoint(x: 0, y: Self.crabY)
        if skin.id == .cozy {
            // a slow, soft ring: whose turn it is to talk
            let r: CGFloat = 58 + sin(t * 1.2) * 2
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(skin.ink.primary.opacity(0.35)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 7]))
            return
        }
        let r: CGFloat = 55 + sin(t * 4) * 3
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
        let half = m.width / 2 + 8, edge = Tuning.Stage.margin
        let x = min(max(p.x, half + edge), max(half + edge, size.width - half - edge))
        let r = CGRect(x: x - m.width / 2 - 8, y: p.y - m.height / 2 - 5, width: m.width + 16, height: m.height + 10)
        ctx.fill(Path(roundedRect: r, cornerRadius: skin.r(4)), with: .color(skin.ink.shade.opacity(0.85)))
        ctx.stroke(Path(roundedRect: r, cornerRadius: skin.r(4)), with: .color(color), lineWidth: 2)
        ctx.draw(resolved, at: CGPoint(x: x, y: p.y))
    }

    private func defeated(_ ctx: inout GraphicsContext, _ c: CGPoint, _ dead: Double, _ col: Color) {
        for j in 0..<3 {
            let kk = max(0, dead - Double(j) * 0.15)
            let r = kk * 600
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(col.opacity(max(0, 1 - kk / 1.2))), lineWidth: 6)
        }
        ctx.draw(Text(skin.cased(skin.wording.defeated)).font(skin.font(.numeral, min(40, max(16, (size.width - 16) / 6.5)), .black)).foregroundColor(skin.ink.ink.opacity(min(1, dead * 2) * max(0, 2.2 - dead))), at: CGPoint(x: c.x, y: c.y + 20))
    }

    /// Cozy defeat: the label and the warmth counting up under the tucked-in cat.
    private func tuckedIn(_ ctx: inout GraphicsContext, _ c: CGPoint, _ dead: Double, _ boss: BattleBoss) {
        let fade = min(1, max(0, (dead - 0.5) / 0.6))
        let amount = boss.face.state == .solo ? Tuning.Round.bountySolo : Tuning.Round.bountyClaude
        let n = Int(amount * min(1, max(0, (dead - 0.8) / 1.0)))
        let y = c.y + 74
        ctx.draw(Text(skin.wording.defeated).font(skin.font(.title, 22, .semibold)).foregroundColor(skin.ink.ink.opacity(fade)), at: CGPoint(x: c.x, y: y))
        ctx.draw(Text(skin.wording.xpAmount(n)).font(skin.font(.numeral, 18, .semibold)).foregroundColor(skin.ink.primary.opacity(fade)), at: CGPoint(x: c.x, y: y + 24))
    }

    /// Homing letters: each flies from its place in the input to the target on an arc, with a short trail.
    private func projectiles(_ ctx: inout GraphicsContext, _ now: Date) {
        var keep: [Shot] = []
        for s in shots {
            guard let pos = anim[s.target]?.pos else { continue }
            let goal = CGPoint(x: pos.x + stageOrigin.x, y: pos.y + stageOrigin.y)
            let k = (now.timeIntervalSince(s.fired) - s.delay) / B.flight
            let cozy = skin.id == .cozy
            if k < 0 {
                keep.append(s)
                ctx.draw(Text(String(s.ch)).font(skin.font(.numeral, cozy ? 20 : 22, cozy ? .semibold : .black)).foregroundColor(skin.ink.ink), at: s.start)
                continue
            }
            if k >= 1 {
                anim[s.target]?.hitAt = now
                if let look = anim[s.target]?.look { addSparks(goal, skin.crab(look), 7) }
                continue
            }
            keep.append(s)
            if cozy {
                // drifts up like steam: a lazy ease, a slow wobble, thinning out
                let e = k * k * (3 - 2 * k)
                let p = CGPoint(x: s.start.x + (goal.x - s.start.x) * e + sin(k * .pi * 3 + Double(s.ch.hashValue % 7)) * 12 * s.side * (1 - k * 0.5),
                                y: s.start.y + (goal.y - s.start.y) * e)
                let glyph = Text(String(s.ch)).font(skin.font(.numeral, 20 - 6 * k, .semibold))
                ctx.drawLayer { l in l.addFilter(.blur(radius: 4)); l.draw(glyph.foregroundColor(skin.ink.primary.opacity(0.35 * (1 - k))), at: p) }
                ctx.draw(glyph.foregroundColor(skin.ink.ink.opacity(1 - 0.7 * k * k)), at: p)
                continue
            }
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
            guard let pos = anim[pop.target]?.pos else { continue }
            let c = CGPoint(x: pos.x + stageOrigin.x, y: pos.y + stageOrigin.y)
            let a = now.timeIntervalSince(pop.born)
            if a < 0 { continue }
            if skin.id == .cozy {
                // hearts and "+1 purr" float up slowly and fade; nothing pops
                let heart = pop.text == "♥"
                let off = heart ? CGFloat(pop.slot - 1) * 20 : 0
                ctx.draw(Text(pop.text).font(skin.font(heart ? .body : .numeral, heart ? 20 : 18, .semibold)).foregroundColor(pop.color.opacity(max(0, 1 - a / 1.4))),
                         at: CGPoint(x: c.x + (heart ? off : 70), y: c.y - (heart ? 44 : 20) - a * 34))
                continue
            }
            let tool = pop.text.hasPrefix("⚙")
            ctx.draw(Text(pop.text).font(skin.font(.numeral, tool ? 12 : 22 + 8 * (1 - a), .black)).foregroundColor(pop.color.opacity(max(0, 1 - a / 1.4))),
                     at: CGPoint(x: c.x + (tool ? -90 : 80), y: c.y - (tool ? -40 : 30) - a * 50))
        }
    }
}
