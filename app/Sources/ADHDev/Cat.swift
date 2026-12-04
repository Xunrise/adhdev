import ADHDevCore
import SwiftUI

/// What a cat is doing this frame; the caller works it out from time, typing and messages.
struct CatPose {
    var t: Double
    /// 0...1: the ear turned towards you (you typed in the last second).
    var earTurn = 0.0
    /// Seconds since a message landed on it; squash and stretch, and a slow blink, play out in the first second.
    var landed = 9.0
    /// 0...1: the tail swishes (it just replied).
    var swish = 0.0
    /// 0...1: the blanket is being pulled over it; past `curlAt` it curls up.
    var tuck = 0.0
    /// The top-bar size: no ground shadow, cushion or blanket.
    var mini = false
}

/// The Cozy boss: a cat drawn in code, in a 170 x 150 box (curled up: 170 x 110) that `draw` centres on the origin.
/// Purring (working, your turn) has happy closed eyes; "wants you" sits up with open eyes, an ear twitch every
/// `Tuning.Cozy.twitchEvery` seconds and a rose cushion glow; "waking up" blinks; each cat keeps its own coat; asleep is curled up with "z z".
enum CatArt {
    static let curlAt = 0.55

    static func draw(_ ctx: inout GraphicsContext, skin: Skin, key: String, among: [String] = [], look: BossLook, pose: CatPose, scale k: CGFloat, phase: Phase? = nil) {
        var p = pose
        if phase == .ship, !p.mini { p.tuck = 1 }   // Serve: tucked in under the blanket
        let ink = skin.ink, fur = skin.fur(key: key, among: among)
        let curled = look.pill == .off || p.tuck > curlAt
        let needs = look.pill == .needs
        var l = ctx
        // squash and stretch around the feet, then the art box onto the origin
        let hit = p.landed < 0.9 ? exp(-4 * p.landed) * sin(p.landed * 14) : 0
        let feetY: CGFloat = curled ? 98 : 140
        l.translateBy(x: -85 * k, y: (curled ? -66 : -87) * k + (curled ? 6 : -8) * k / 0.8)
        l.scaleBy(x: k, y: k)
        l.translateBy(x: 85, y: feetY)
        l.scaleBy(x: 1 + 0.10 * hit, y: 1 - 0.14 * hit)
        l.translateBy(x: -85, y: -feetY)

        if !p.mini {
            if needs {
                let glow = 0.35 + 0.15 * sin(p.t * 1.6)
                l.fill(Path(ellipseIn: CGRect(x: 0, y: feetY - 22, width: 170, height: 40)), with: .color(ink.wantsGlow.opacity(glow)))
            }
            l.fill(Path(ellipseIn: CGRect(x: 5, y: feetY, width: 160, height: 20)), with: .color(ink.ink.opacity(0.10)))
        }
        let breathe = 1 + 0.025 * sin(p.t * (curled ? 1.6 : 2.0))
        l.translateBy(x: 85, y: feetY)
        l.scaleBy(x: 1, y: breathe)
        l.translateBy(x: -85, y: -feetY)

        let lid = lidClosed(look, p)
        if curled { curledCat(&l, skin, fur, p, lid: lid) } else { sittingCat(&l, skin, fur, look, p, tall: needs, lid: lid) }
        if p.tuck > 0, !p.mini { blanket(&l, skin, p, curled: curled) }
        if !p.mini {
            // the prop sits at the cat's left foot, inside its box
            let y = feetY - 12
            switch phase {
            case .proto:   // a ball of yarn
                l.fill(Path(ellipseIn: CGRect(x: 2, y: y - 10, width: 22, height: 22)), with: .color(ink.hp))
                var thread = Path()
                thread.addArc(center: CGPoint(x: 13, y: y + 1), radius: 7, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                thread.move(to: CGPoint(x: 6, y: y - 2)); thread.addQuadCurve(to: CGPoint(x: 20, y: y + 4), control: CGPoint(x: 12, y: y + 6))
                l.stroke(thread, with: .color(ink.shade.opacity(0.7)), lineWidth: 1.5)
            case .spec:   // a recipe card
                let card = Path(roundedRect: CGRect(x: 0, y: y - 8, width: 24, height: 20), cornerRadius: 3)
                l.fill(card, with: .color(ink.shade))
                l.stroke(card, with: .color(ink.ink.opacity(0.25)), lineWidth: 1)
                for i in 0..<3 { l.fill(Path(CGRect(x: 4, y: y - 3 + CGFloat(i) * 5, width: i == 0 ? 12 : 16, height: 1.5)), with: .color(ink.muted)) }
            case .plan:   // a mug
                l.fill(Path(roundedRect: CGRect(x: 2, y: y - 4, width: 17, height: 16), cornerRadius: 4), with: .color(ink.primary))
                l.stroke(Path(ellipseIn: CGRect(x: 14, y: y, width: 9, height: 8)), with: .color(ink.primary), lineWidth: 2.2)
                var steam = Path()
                steam.move(to: CGPoint(x: 8, y: y - 8)); steam.addQuadCurve(to: CGPoint(x: 10, y: y - 16), control: CGPoint(x: 4, y: y - 12))
                l.stroke(steam, with: .color(ink.muted), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            case .build:   // a warm loaf
                l.fill(Path(roundedRect: CGRect(x: 0, y: y - 3, width: 27, height: 15), cornerRadius: 7), with: .color(ink.warn))
                for x in [7.0, 13.0, 19.0] {
                    var cut = Path()
                    cut.move(to: CGPoint(x: x, y: y)); cut.addLine(to: CGPoint(x: x + 3, y: y + 4))
                    l.stroke(cut, with: .color(ink.shade.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
            case .ship:    // a bow on the blanket
                var bow = Path()
                bow.move(to: CGPoint(x: 134, y: 66)); bow.addLine(to: CGPoint(x: 120, y: 58)); bow.addLine(to: CGPoint(x: 120, y: 74)); bow.closeSubpath()
                bow.move(to: CGPoint(x: 134, y: 66)); bow.addLine(to: CGPoint(x: 148, y: 58)); bow.addLine(to: CGPoint(x: 148, y: 74)); bow.closeSubpath()
                l.fill(bow, with: .color(ink.hp))
                l.fill(Path(ellipseIn: CGRect(x: 130, y: 62, width: 8, height: 8)), with: .color(ink.primary))
            case nil: break
            }
        }
    }

    // MARK: sitting

    private static func sittingCat(_ l: inout GraphicsContext, _ skin: Skin, _ fur: Color, _ look: BossLook, _ p: CatPose, tall: Bool, lid: Double) {
        let ink = skin.ink
        let top: CGFloat = tall ? 62 : 70
        // tail first, behind the body
        let sway = sin(p.t * 1.2) * 3 + sin(p.t * 3.2) * 9 * p.swish
        var tail = Path()
        tail.move(to: CGPoint(x: 145, y: 134))
        tail.addCurve(to: CGPoint(x: 154 + sway * 0.5, y: 104), control1: CGPoint(x: 168 + sway, y: 134), control2: CGPoint(x: 166 + sway, y: 108))
        l.stroke(tail, with: .color(fur), style: StrokeStyle(lineWidth: 11, lineCap: .round))

        var body = Path()
        body.move(to: CGPoint(x: tall ? 30 : 25, y: 138))
        body.addCurve(to: CGPoint(x: 85, y: top), control1: CGPoint(x: tall ? 30 : 25, y: tall ? 88 : 92), control2: CGPoint(x: tall ? 50 : 48, y: top))
        body.addCurve(to: CGPoint(x: tall ? 140 : 145, y: 138), control1: CGPoint(x: tall ? 120 : 122, y: top), control2: CGPoint(x: tall ? 140 : 145, y: tall ? 88 : 92))
        body.closeSubpath()
        l.fill(body, with: .color(fur))

        // ears: base, tip, inner corner; the right one twitches or turns
        let twitch = tall ? Self.twitch(p.t) : 0
        let leftEar = ear(CGPoint(x: tall ? 56 : 55, y: top + 8), CGPoint(x: tall ? 46 : 48, y: tall ? 34 : 46), CGPoint(x: tall ? 76 : 74, y: top), angle: -0.12 * p.earTurn)
        let rightEar = ear(CGPoint(x: tall ? 114 : 115, y: top + 8), CGPoint(x: tall ? 128 : 122, y: tall ? 38 : 46), CGPoint(x: 96, y: top), angle: twitch + 0.3 * p.earTurn)
        l.fill(leftEar, with: .color(fur))
        l.fill(rightEar, with: .color(fur))
        let inner = ink.hp.opacity(0.45)
        l.fill(ear(CGPoint(x: 57, y: top + 2), CGPoint(x: tall ? 52 : 52, y: top - 16), CGPoint(x: 67, y: top - 2), angle: -0.12 * p.earTurn), with: .color(inner))
        l.fill(ear(CGPoint(x: 113, y: top + 2), CGPoint(x: 118, y: top - 16), CGPoint(x: 103, y: top - 2), angle: twitch + 0.3 * p.earTurn), with: .color(inner))

        eyes(&l, skin, y: tall ? 92 : 98, left: tall ? 70 : 71, right: tall ? 100 : 99, lid: lid)
        var nose = Path()
        let ny: CGFloat = tall ? 102 : 106
        nose.move(to: CGPoint(x: 81, y: ny)); nose.addLine(to: CGPoint(x: 89, y: ny)); nose.addLine(to: CGPoint(x: 85, y: ny + 5)); nose.closeSubpath()
        l.fill(nose, with: .color(ink.primary))
        if tall {
            var mouth = Path()
            mouth.move(to: CGPoint(x: 78, y: 112)); mouth.addQuadCurve(to: CGPoint(x: 92, y: 112), control: CGPoint(x: 85, y: 117))
            l.stroke(mouth, with: .color(ink.eye), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        }
    }

    // MARK: curled up

    private static func curledCat(_ l: inout GraphicsContext, _ skin: Skin, _ fur: Color, _ p: CatPose, lid: Double) {
        let ink = skin.ink
        var tail = Path()
        tail.move(to: CGPoint(x: 150, y: 96)); tail.addCurve(to: CGPoint(x: 70, y: 92), control1: CGPoint(x: 150, y: 80), control2: CGPoint(x: 110, y: 84))
        l.stroke(tail, with: .color(fur), style: StrokeStyle(lineWidth: 10, lineCap: .round))
        l.stroke(tail, with: .color(ink.ink.opacity(0.08)), style: StrokeStyle(lineWidth: 10, lineCap: .round))
        var body = Path()
        body.move(to: CGPoint(x: 20, y: 98))
        body.addCurve(to: CGPoint(x: 95, y: 40), control1: CGPoint(x: 20, y: 50), control2: CGPoint(x: 60, y: 34))
        body.addCurve(to: CGPoint(x: 150, y: 98), control1: CGPoint(x: 135, y: 46), control2: CGPoint(x: 152, y: 70))
        body.closeSubpath()
        l.fill(body, with: .color(fur))
        var e1 = Path(), e2 = Path()
        e1.move(to: CGPoint(x: 40, y: 60)); e1.addLine(to: CGPoint(x: 38, y: 36)); e1.addLine(to: CGPoint(x: 56, y: 50)); e1.closeSubpath()
        e2.move(to: CGPoint(x: 70, y: 46)); e2.addLine(to: CGPoint(x: 76, y: 24)); e2.addLine(to: CGPoint(x: 86, y: 44)); e2.closeSubpath()
        l.fill(e1, with: .color(fur)); l.fill(e2, with: .color(fur))
        for x in [52.0, 74.0] {
            var a = Path()
            a.move(to: CGPoint(x: x - 6, y: 68)); a.addQuadCurve(to: CGPoint(x: x + 6, y: 68), control: CGPoint(x: x, y: 73))
            l.stroke(a, with: .color(ink.eye), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        }
        if !p.mini {
            for (i, (x, y, size)) in [(112.0, 34.0, 16.0), (124.0, 22.0, 12.0)].enumerated() {
                let drift = sin(p.t * 1.1 + Double(i) * 1.3) * 2
                l.draw(Text("z").font(skin.font(.title, size, .semibold)).foregroundColor(ink.muted), at: CGPoint(x: x + drift, y: y - drift))
            }
        }
    }

    // MARK: parts

    /// A triangle turned by `angle` around its base corner.
    private static func ear(_ base: CGPoint, _ tip: CGPoint, _ inner: CGPoint, angle: Double) -> Path {
        var p = Path()
        p.move(to: base); p.addLine(to: tip); p.addLine(to: inner); p.closeSubpath()
        let t = CGAffineTransform(translationX: base.x, y: base.y).rotated(by: angle).translatedBy(x: -base.x, y: -base.y)
        return p.applying(t)
    }

    /// The needs-you ear twitch: a quick wiggle at the start of every `Tuning.Cozy.twitchEvery` seconds.
    static func twitch(_ t: Double) -> Double {
        let ph = t.truncatingRemainder(dividingBy: Tuning.Cozy.twitchEvery)
        return ph < Tuning.Cozy.twitchLength ? sin(ph / Tuning.Cozy.twitchLength * .pi * 3) * 0.24 : 0
    }

    /// 1 = eyes shut. Purring cats keep them shut, "wants you" and "waking up" look at you and blink; a landed
    /// message opens a shut pair and closes it again slowly, or slowly blinks an open pair.
    static func lidClosed(_ look: BossLook, _ p: CatPose) -> Double {
        let openBase = look.pill == .needs || look.pill == .starting
        var c = openBase ? 0.0 : 1.0
        let period = look.pill == .starting ? 2.4 : 4.5
        let ph = p.t.truncatingRemainder(dividingBy: period)
        if openBase, ph < 0.18 { c = max(c, sin(ph / 0.18 * .pi)) }
        if p.landed < 1.2 {
            let k = p.landed / 1.2
            c = openBase ? max(c, sin(k * .pi)) : min(c, smooth(k))
        }
        return c
    }

    private static func smooth(_ x: Double) -> Double { let k = min(1, max(0, x)); return k * k * (3 - 2 * k) }

    private static func eyes(_ l: inout GraphicsContext, _ skin: Skin, y: CGFloat, left: CGFloat, right: CGFloat, lid: Double) {
        for x in [left, right] {
            if lid > 0.85 {
                var a = Path()
                a.move(to: CGPoint(x: x - 7, y: y)); a.addQuadCurve(to: CGPoint(x: x + 7, y: y), control: CGPoint(x: x, y: y - 6))
                l.stroke(a, with: .color(skin.ink.eye), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            } else {
                let h = max(2, 12 * (1 - lid))
                l.fill(Path(ellipseIn: CGRect(x: x - 6, y: y - h / 2, width: 12, height: h)), with: .color(skin.ink.eye))
                if lid < 0.4 { l.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 5, width: 4, height: 4)), with: .color(skin.ink.shade)) }
            }
        }
    }

    /// The knitted blanket, pulled in from the left over the body; the head stays out.
    private static func blanket(_ l: inout GraphicsContext, _ skin: Skin, _ p: CatPose, curled: Bool) {
        let e = 1 - pow(1 - min(1, p.tuck / 0.8), 3)
        let (top, bottom): (CGFloat, CGFloat) = curled ? (58, 104) : (92, 142)
        let dx = -180 * (1 - e)
        let rect = CGRect(x: 14 + dx, y: top, width: 142, height: bottom - top)
        let shape = Path(roundedRect: rect, cornerRadius: 16)
        l.fill(shape, with: .color(skin.ink.blanket))
        var stripes = l
        stripes.clip(to: shape)
        for i in 0..<5 {
            stripes.fill(Path(CGRect(x: rect.minX, y: rect.minY + 7 + CGFloat(i) * 10, width: rect.width, height: 3)), with: .color(skin.ink.shade.opacity(0.55)))
        }
        l.stroke(shape, with: .color(skin.ink.ink.opacity(0.18)), lineWidth: 1.5)
    }
}

/// The boss as the skin draws it: Neon's pixel crab or Cozy's cat. One switch for the stage and the mini versions.
enum BossArt {
    /// Battle size, around the origin of the boss's footprint. `flash` whitens a crab for a frame; `fade` is the
    /// crab's defeat fade.
    static func draw(_ ctx: inout GraphicsContext, skin: Skin, key: String, among: [String] = [], look: BossLook, pose: CatPose, flash: Bool = false, fade: Double = 1, phase: Phase? = nil) {
        let phase = override(phase)
        switch skin.id {
        case .neon:
            var l = ctx
            l.opacity = fade
            CrabArt.draw(&l, skin: skin, col: flash ? skin.ink.ink : skin.crab(look), flash: flash, center: .zero, px: 7,
                         step: Int(pose.t * (look.scurries ? 10 : 3)) % 2 == 0, blink: pose.t.truncatingRemainder(dividingBy: 4) < 0.12,
                         phase: phase, glow: 18, glowAlpha: 0.9)
        case .cozy:
            CatArt.draw(&ctx, skin: skin, key: key, among: among, look: look, pose: pose, scale: 0.8, phase: phase)
        }
    }

    /// Top bar and task view: a crab of 2 pt pixels or a small cat.
    static func drawMini(_ ctx: inout GraphicsContext, _ size: CGSize, skin: Skin, key: String, among: [String] = [], look: BossLook, t: Double, phase: Phase? = nil) {
        let phase = override(phase)
        switch skin.id {
        case .neon:
            var c = CGPoint(x: size.width / 2, y: size.height / 2 + 1)
            if look.shakes { c.x += sin(t * 40) * 1.2 }
            CrabArt.draw(&ctx, skin: skin, col: skin.crab(look), center: c, px: 2, step: Int(t * (look.scurries ? 10 : 3)) % 2 == 0,
                         blink: t.truncatingRemainder(dividingBy: 4) < 0.2, phase: phase, mini: true, glow: 3)
        case .cozy:
            var l = ctx
            l.translateBy(x: size.width / 2, y: size.height / 2)
            CatArt.draw(&l, skin: skin, key: key, among: among, look: look, pose: CatPose(t: t, mini: true), scale: 0.2, phase: phase)
        }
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
