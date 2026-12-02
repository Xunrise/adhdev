import DashCore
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
    }
    struct Shot { let ch: Character; let start: CGPoint; let fired: Date; let delay: Double; let side: CGFloat; let target: String }
    struct Spark { let p: CGPoint; let v: CGVector; let born: Date; let color: Color }
    struct Pop { let text: String; let born: Date; let target: String; let color: Color }

    private(set) var toasts: [Toast] = []
    /// Bumped by an error (red screen-edge flash) and by anything that shakes the screen.
    private(set) var hits = 0
    private(set) var shakes = 0
    private(set) var shakePower = 0.0
    /// Last attack per boss: the dialogue types from it, the "!" bubble lives 4 s from it.
    private(set) var attacks: [String: Date] = [:]

    @ObservationIgnored var anim: [String: Anim] = [:]
    @ObservationIgnored var shots: [Shot] = []
    @ObservationIgnored var sparks: [Spark] = []
    @ObservationIgnored var pops: [Pop] = []
    @ObservationIgnored var size = CGSize(width: 800, height: 600)
    @ObservationIgnored var lastFrame = Date()
    /// The current skin, set by the screen and by every frame; colours of new sparks and pops come from it.
    @ObservationIgnored var skin = Skin.neon

    // MARK: reacting to the session stream

    /// Turns session events into juice. `spoken` is the length of the reply of the attacking boss.
    func handle(_ key: String, _ events: [BossEvent], isTarget: Bool, look: BossLook, spoken: Int) {
        for e in events {
            switch e {
            case .attack:
                attacks[key] = Date()
                Sound.attack()
                if isTarget { Sound.blips(spoken, rate: Prefs.double(Prefs.Key.typeRate), after: B.orbFlight) }
                shake(10, after: B.orbFlight)
            case .warn(let text):
                toast(key, text, isError: false)
                Sound.release(0.3)
                shake(4)
            case .error(let text):
                toast(key, text, isError: true)
                hits += 1
                Sound.attack()
                shake(16)
            case .status:
                Sound.hover(0.3)
            case .tool(let title):
                pops.append(Pop(text: "⚙ " + title, born: Date(), target: key, color: skin.ink.primary))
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
        Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            shakePower = power * Prefs.double(Prefs.Key.shake)
            shakes += 1
        }
    }

    // MARK: scene

    func burst(_ p: CGPoint, _ color: Color, _ n: Int, speed: CGFloat = 220) {
        guard Prefs.bool(Prefs.Key.sparks) else { return }
        let now = Date()
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi + Double.random(in: 0...0.5)
            let s = speed * CGFloat.random(in: 0.4...1)
            sparks.append(Spark(p: p, v: CGVector(dx: cos(a) * s, dy: sin(a) * s), born: now, color: color))
        }
    }

    static let charW: CGFloat = 14, lineH: CGFloat = 28

    /// Canvas position of every character of `text` as laid out in the input field (last line at the bottom).
    func layout(_ text: String) -> [(Character, CGPoint)] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let bottom = size.height - 42
        var out: [(Character, CGPoint)] = []
        for (li, line) in lines.enumerated() {
            let y = bottom - CGFloat(lines.count - 1 - li) * Self.lineH
            let x0 = size.width / 2 - CGFloat(line.count) * Self.charW / 2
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
        Sound.volley(laid.count, gap: skin.motion.letterGap, flight: skin.motion.flight)
        let total = Double(laid.count) * skin.motion.letterGap + skin.motion.flight
        Task {
            try? await Task.sleep(for: .seconds(total))
            pops.append(Pop(text: skin.cased(skin.wording.sent), born: Date(), target: target, color: skin.ink.primary))
            landed()
        }
    }

    func pick(at p: CGPoint, among keys: [String]) -> String? {
        keys.compactMap { k in anim[k].map { (k, hypot($0.pos.x - p.x, $0.pos.y - p.y)) } }
            .filter { $0.1 < B.pickRadius }.min { $0.1 < $1.1 }?.0
    }
}
