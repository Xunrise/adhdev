import ADHDevCore
import SwiftUI

/// The Cozy stage: a dusk window with rain, a lamp with a slow breathing glow, a floor and a rug. Drawn inside the
/// stage rectangle only. In the narrow strip (reading mode) there is no window and no lamp, only floor and rug.
enum Room {
    /// `lamp` is 0...1: how far the lamp has brightened since a tuck-in.
    static func draw(_ ctx: inout GraphicsContext, _ size: CGSize, count: Int, t: Double, skin: Skin, lamp boost: Double) {
        let ink = skin.ink
        let mode = StageLayout.mode(width: size.width)
        let w = size.width, h = size.height
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ink.stage))
        let floorY = mode == .row ? max(h * 0.42, (StageLayout.window(size: size, mode: mode)?.maxY ?? 0) + 6) : h * 0.12
        ctx.fill(Path(CGRect(x: 0, y: floorY, width: w, height: h - floorY)), with: .color(ink.ink.opacity(0.05)))
        ctx.fill(Path(CGRect(x: 0, y: floorY, width: w, height: 2)), with: .color(ink.ink.opacity(0.06)))

        // the rug the cats sit on: one band in the row, a small one under each cat in the strip
        if mode == .row {
            let rug = CGRect(x: 18, y: floorY + (h - floorY) * 0.28, width: max(0, w - 36), height: (h - floorY) * 0.6)
            stripedRug(&ctx, rug, skin: skin)
        } else {
            for slot in StageLayout.slots(size: size, count: count) { stripedRug(&ctx, StageLayout.rug(of: slot), skin: skin) }
        }

        guard mode == .row, let win = StageLayout.window(size: size, mode: mode), let lamp = StageLayout.lamp(size: size, mode: mode) else { return }
        window(&ctx, win, t: t, skin: skin)
        lampLight(&ctx, lamp, t: t, skin: skin, boost: boost)
    }

    private static func stripedRug(_ ctx: inout GraphicsContext, _ rug: CGRect, skin: Skin) {
        let shape = Path(roundedRect: rug, cornerRadius: min(rug.height / 2, 60))
        ctx.fill(shape, with: .color(skin.ink.rug.opacity(0.8)))
        var stripes = ctx
        stripes.clip(to: shape)
        var x = rug.minX
        var odd = false
        while x < rug.maxX {
            if odd { stripes.fill(Path(CGRect(x: x, y: rug.minY, width: 18, height: rug.height)), with: .color(skin.ink.shade.opacity(0.22))) }
            x += 18; odd.toggle()
        }
    }

    private static func window(_ ctx: inout GraphicsContext, _ r: CGRect, t: Double, skin: Skin) {
        let ink = skin.ink
        let frame = Path(roundedRect: r, cornerSize: CGSize(width: r.width / 2.4, height: 14), style: .continuous)
        ctx.fill(frame, with: .color(ink.rug))
        let glass = r.insetBy(dx: 7, dy: 7)
        let pane = Path(roundedRect: glass, cornerSize: CGSize(width: glass.width / 2.4, height: 10), style: .continuous)
        ctx.fill(pane, with: .color(ink.dusk))
        var g = ctx
        g.clip(to: pane)
        g.fill(Path(ellipseIn: CGRect(x: glass.midX + glass.width * 0.1, y: glass.minY + 10, width: 22, height: 22)), with: .color(ink.lamp.opacity(0.85)))
        g.fill(Path(ellipseIn: CGRect(x: glass.midX + glass.width * 0.1 - 6, y: glass.minY + 8, width: 22, height: 22)), with: .color(ink.dusk))
        for i in 0..<9 {
            let period = 1.1 + Double(i % 4) * 0.35
            let k = ((t / period) + Double(i) * 0.37).truncatingRemainder(dividingBy: 1)
            let x = glass.minX + glass.width * (0.08 + 0.105 * Double(i))
            let y = glass.minY + (glass.height + 20) * k - 10
            var drop = Path()
            drop.move(to: CGPoint(x: x, y: y)); drop.addLine(to: CGPoint(x: x - 1.5, y: y + 10))
            g.stroke(drop, with: .color(ink.blanket.opacity(0.6)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        ctx.fill(Path(CGRect(x: r.midX - 3, y: glass.minY, width: 6, height: glass.height)), with: .color(ink.rug))
        ctx.fill(Path(CGRect(x: glass.minX, y: glass.midY + glass.height * 0.1, width: glass.width, height: 5)), with: .color(ink.rug))
    }

    /// The lamp stands in `rect` (shade at the top, pole to the bottom edge); its glow breathes slowly and swells for a
    /// while after a tuck-in. The glow is light, not an object: it spills over the room softly.
    private static func lampLight(_ ctx: inout GraphicsContext, _ rect: CGRect, t: Double, skin: Skin, boost: Double) {
        let ink = skin.ink
        let x = rect.midX, top = rect.minY
        let breath = 0.5 + 0.5 * sin(t * 0.9)
        let radius = 120 + 18 * breath + 70 * boost
        let alpha = 0.22 + 0.08 * breath + 0.3 * boost
        let center = CGPoint(x: x, y: top + 20)
        ctx.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                 with: .radialGradient(Gradient(colors: [ink.lamp.opacity(alpha), ink.lamp.opacity(0)]), center: center, startRadius: 0, endRadius: radius))
        let shadeH = min(36, rect.height * 0.7)
        ctx.fill(Path(CGRect(x: x - 3, y: top + shadeH, width: 6, height: max(0, rect.maxY - top - shadeH))), with: .color(ink.muted.opacity(0.55)))
        var shade = Path()
        shade.move(to: CGPoint(x: rect.minX, y: top + shadeH)); shade.addLine(to: CGPoint(x: x - 10, y: top)); shade.addLine(to: CGPoint(x: x + 10, y: top)); shade.addLine(to: CGPoint(x: rect.maxX, y: top + shadeH)); shade.closeSubpath()
        ctx.fill(shade, with: .color(ink.lamp))
        ctx.stroke(shade, with: .color(ink.ink.opacity(0.18)), lineWidth: 1)
    }
}
