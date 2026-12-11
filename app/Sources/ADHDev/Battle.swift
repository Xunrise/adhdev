import ADHDevCore
import SwiftUI

private typealias B = Tuning.Battle

/// Everything the battle remembers between frames. Two kinds of state live here on purpose:
/// - observed: what SwiftUI overlays draw (toasts, the red flash, shake triggers, when each boss last attacked);
/// - `@ObservationIgnored`: what only the Canvas reads every frame (positions, projectiles, sparks).
/// The Canvas therefore never invalidates the overlays and the overlays never wait for the Canvas.
@MainActor @Observable
final class Battle {
    struct Toast: Identifiable { let id = UUID(); let key: String; let isError: Bool; let text: String }
    struct Anim {
        var pos = CGPoint(x: -500, y: -500)
        var hitAt = Date.distantPast
        var victoryAt: Date?
        /// Bars ease towards their values.
        var hp = 1.0
        var mana = 1.0
        /// 0...1: the HUD's bars and status line fade in while the mouse is on this boss.
        var hud = 0.0
        var look = BossLook.of(.none)
        /// Cozy: how far the ear is turned to you (0...1), and when a message last landed on this cat.
        var ear = 0.0
        var landedAt: Date?
    }
    struct Shot { let ch: Character; let start: CGPoint; let fired: Date; let delay: Double; let side: CGFloat; let target: String }
    struct Spark { let p: CGPoint; let v: CGVector; let born: Date; let color: Color }
    struct Pop { let text: String; let born: Date; let target: String; let color: Color; var slot = 0 }

    private(set) var toasts: [Toast] = []
    /// Bumped by an error (red screen-edge flash) and by anything that shakes the screen.
    private(set) var hits = 0
    private(set) var shakes = 0
    private(set) var shakePower = 0.0
    /// Last attack per boss: the orb and the "!" bubble live from it.
    private(set) var attacks: [String: Date] = [:]
    /// Batches of effects still alive. The full-screen overlay for letters, sparks and pops is mounted only while
    /// this is above zero.
    private(set) var fxCount = 0

    @ObservationIgnored var anim: [String: Anim] = [:]
    @ObservationIgnored var shots: [Shot] = []
    @ObservationIgnored var sparks: [Spark] = []
    @ObservationIgnored var pops: [Pop] = []
    @ObservationIgnored var size = CGSize(width: 800, height: 600)
    /// Where the stage and the input sit in the "fight" coordinate space; letters, sparks and pops live in it.
    @ObservationIgnored var stageOrigin = CGPoint.zero
    @ObservationIgnored var inputFrame = CGRect.zero
    /// The pointer on the stage (stage coordinates), nil when it is elsewhere.
    @ObservationIgnored var hover: CGPoint?
    @ObservationIgnored var slots: [StageLayout.Slot] = []
    @ObservationIgnored var order: [String] = []
    /// When the player last typed; the Cozy cat turns its ear to you for a second after.
    @ObservationIgnored var lastTyped = Date.distantPast
    /// When the last cat was tucked in; the Cozy lamp glows brighter for a while after.
    @ObservationIgnored var tuckedAt: Date?
    #if DEBUG
    /// Snapshots: the boss shown as hovered.
    @ObservationIgnored var forceHover: String?
    #endif
    @ObservationIgnored var lastFrame = Date()
    /// The current skin, set by the screen and by every frame; colours of new sparks and pops come from it.
    @ObservationIgnored var skin = Skin.neon

    // MARK: reacting to the session stream

    /// Turns session events into juice. `spoken` is the length of the reply of the attacking boss.
    func handle(_ key: String, _ events: [BossEvent], isTarget: Bool, look: BossLook, spoken: Int) {
        for e in events {
            switch e {
            case .attack(let needsYou):
                if needsYou, skin.motion.needsFlash { hits += 1 }
                attacks[key] = Date()
                if needsYou { Sound.needsYou() } else { Sound.attack() }
                if isTarget { Sound.blips(spoken, rate: skin.id == .cozy ? skin.motion.revealRate : Prefs.double(Prefs.Key.typeRate), after: B.orbFlight) }
                shake(10, after: B.orbFlight)
            case .warn(let text):
                toast(key, text, isError: false)
                Sound.release(0.3)
                shake(4)
            case .error(let text):
                toast(key, text, isError: true)
                if skin.motion.needsFlash { hits += 1 }
                Sound.attack()
                shake(16)
            case .status:
                Sound.hover(0.3)
            case .tool(let title):
                pops.append(Pop(text: "⚙ " + title, born: Date(), target: key, color: skin.ink.primary))
                fx(1.5)
                if let p = anim[key]?.pos { burst(p, skin.crab(look), 6, speed: 120) }
                Sound.hover(0.6)
            }
        }
    }

    private func toast(_ key: String, _ text: String, isError: Bool) {
        let t = Toast(key: key, isError: isError, text: text)
        withAnimation(.spring(response: 0.25, dampingFraction: 0.6)) { toasts = Array((toasts + [t]).suffix(4)) }
        Task {
            try? await Task.sleep(for: .seconds(B.toastSeconds))
            withAnimation(.easeOut(duration: 0.3)) { toasts.removeAll { $0.id == t.id } }
        }
    }

    func shake(_ power: Double, after delay: Double = 0) {
        guard skin.motion.shakes else { return }
        Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            shakePower = power * Prefs.double(Prefs.Key.shake)
            shakes += 1
        }
    }

    // MARK: scene

    /// Keeps the effects overlay mounted for `life` seconds.
    func fx(_ life: Double) {
        fxCount += 1
        Task {
            try? await Task.sleep(for: .seconds(life))
            fxCount -= 1
        }
    }

    /// Sparks from `p`, in stage coordinates unless `fight` says it is already in the fight's.
    func burst(_ p: CGPoint, _ color: Color, _ n: Int, speed: CGFloat = 220, fight: Bool = false) {
        guard Prefs.bool(Prefs.Key.sparks), skin.motion.sparks > 0 else { return }
        fx(1)
        addSparks(fight ? p : CGPoint(x: p.x + stageOrigin.x, y: p.y + stageOrigin.y), color, n, speed: speed)
    }

    /// The same, without touching observed state: safe while the overlay is drawing.
    func addSparks(_ p: CGPoint, _ color: Color, _ n: Int, speed: CGFloat = 220) {
        guard Prefs.bool(Prefs.Key.sparks), skin.motion.sparks > 0 else { return }
        let now = Date()
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi + Double.random(in: 0...0.5)
            let s = speed * CGFloat.random(in: 0.4...1)
            sparks.append(Spark(p: p, v: CGVector(dx: cos(a) * s, dy: sin(a) * s), born: now, color: color))
        }
    }

    static let charW: CGFloat = 14, lineH: CGFloat = 28

    /// Position (fight coordinates) of every character of `text` as laid out in the input field (last line at the
    /// bottom, the field's own 8 pt padding below it).
    func layout(_ text: String) -> [(Character, CGPoint)] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let f = inputFrame == .zero ? CGRect(x: 0, y: size.height - 60, width: size.width, height: 44) : inputFrame
        let bottom = f.maxY - 8 - Self.lineH / 2
        var out: [(Character, CGPoint)] = []
        for (li, line) in lines.enumerated() {
            let y = bottom - CGFloat(lines.count - 1 - li) * Self.lineH
            let x0 = f.midX - CGFloat(line.count) * Self.charW / 2
            for (i, c) in line.enumerated() { out.append((c, CGPoint(x: x0 + CGFloat(i) * Self.charW + Self.charW / 2, y: y))) }
        }
        return out
    }

    /// Sends each letter of `text` at `target` as a homing projectile; calls `landed` when the last one hits.
    func volley(_ text: String, at target: String, landed: @escaping @MainActor () -> Void) {
        let laid = layout(text)
        let now = Date()
        shots += laid.enumerated().compactMap { i, e in
            e.0 == " " ? nil : Shot(ch: e.0, start: e.1, fired: now, delay: Double(i) * skin.motion.letterGap, side: i % 2 == 0 ? 1 : -1, target: target)
        }
        var starts: [Int] = []
        for (i, e) in laid.enumerated() where e.0 != " " && (i == 0 || laid[i - 1].0 == " " || laid[i - 1].0 == "\n") { starts.append(i) }
        Sound.volley(laid.count, gap: skin.motion.letterGap, flight: skin.motion.flight, wordStarts: starts)
        let total = Double(laid.count) * skin.motion.letterGap + skin.motion.flight
        fx(total + 2)
        Task {
            try? await Task.sleep(for: .seconds(total))
            let now = Date()
            pops.append(Pop(text: skin.cased(skin.wording.sent), born: now, target: target, color: skin.ink.primary))
            anim[target]?.landedAt = now
            for i in 0..<skin.motion.hearts { pops.append(Pop(text: "♥", born: now.addingTimeInterval(Double(i) * 0.18), target: target, color: skin.ink.hp, slot: i)) }
            if skin.motion.hearts > 0 { Sound.purr() }
            landed()
        }
    }

    /// The boss under a point of the stage.
    func pick(at p: CGPoint, now: Date = Date()) -> String? {
        StageLayout.pick(p, slots: slots, at: now.timeIntervalSinceReferenceDate).flatMap { order.indices.contains($0) ? order[$0] : nil }
    }
}
