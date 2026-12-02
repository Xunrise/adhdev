import DashCore
import SwiftUI

private typealias B = Tuning.Battle

/// Focus mode as a boss fight. The fight runs in the daemon; leaving the screen does not stop it.
///
/// Layers, from the back: starfield (15 fps), the Canvas stage (display rate: crabs, HUDs, projectiles), SwiftUI
/// overlays that animate themselves only when something happens (dialogue, toasts, red flash), then the chrome
/// (buttons, panels, input) which redraws only on its own state. Nothing animates while the window is inactive,
/// and nothing exists once the screen is left.
struct BattleScreen: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    let fightID: Int
    @State private var battle = Battle()
    @State private var text = ""
    @State private var showQuest = true
    @State private var showLog = true

    var body: some View {
        let fight = fights.fight(id: fightID)
        let keys = fight?.keys ?? []
        let target = fights.target.flatMap { keys.contains($0) ? $0 : nil } ?? keys.first
        ZStack {
            Starfield()
            ZStack {
                BattleStage(keys: keys, battle: battle, target: target, typedLines: text.split(separator: "\n", omittingEmptySubsequences: false).count)
                if let target { BattleDialogue(key: target, battle: battle) }
                BattleToasts(battle: battle)
                EdgeFlash(battle: battle)
            }
            .shake(battle)
            chrome(keys: keys, target: target)
        }
        .background(skin.ink.stage)
        .foregroundColor(skin.ink.ink)
        .watchSessions(keys)
        .onAppear { enter() }
        .onChange(of: skin.id, initial: true) { battle.skin = skin }
        .onDisappear { fights.leaveBattle(); fights.onEvents = nil }
        .onChange(of: keys) { _, k in
            if fights.loaded, k.isEmpty { nav.go(.home) }
            if fights.target == nil || !k.contains(fights.target ?? "") { fights.target = k.first }
        }
        .onChange(of: fights.loaded) { _, loaded in if loaded, fights.fight(id: fightID) == nil { nav.go(.home) } }
    }

    private func enter() {
        fights.enterBattle(fightID)
        if fights.target == nil || fights.fight(id: fightID)?.keys.contains(fights.target ?? "") != true { fights.target = fights.fight(id: fightID)?.keys.first }
        fights.onEvents = { [weak battle, weak fights] key, events in
            guard let battle, let fights, let card = fights.boss(key)?.boss.session else { return }
            let face = Face(card: card, view: fights.session(key)?.view)
            battle.handle(key, events, isTarget: key == fights.target, look: BossLook.of(face.state), spoken: Dialogue.text(face).count)
        }
    }

    private func chrome(keys: [String], target: String?) -> some View {
        VStack {
            HStack(alignment: .top, spacing: 10) {
                FocusDock()
                ComboMeterView()
                NavButton(label: showQuest ? skin.wording.hideQuest : skin.wording.quest) { withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { showQuest.toggle() } }
                Spacer()
                NavButton(label: showLog ? skin.wording.hideLog : skin.wording.combatLog) { withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { showLog.toggle() } }
                NavButton(label: skin.wording.leaveFight, action: leave)
                    // keyboardShortcut only fires on a real Button, so a hidden one carries Esc
                    .background(Button("", action: leave).keyboardShortcut(.cancelAction).opacity(0))
            }
            .padding(20)
            HStack(alignment: .top) {
                if showQuest, let target {
                    QuestLog(key: target).id(target)  // a new target slides in a fresh page
                        .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .opacity))
                        .padding(.leading, 20)
                }
                Spacer()
                if showLog {
                    CombatLogPanel(keys: keys, target: target).padding(.trailing, 20)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            Spacer()
            BattleInput(text: $text, battle: battle, keys: keys, target: target, leave: leave)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: target)
    }

    private func leave() { Sound.release(0.4); nav.go(.home) }
}

// MARK: - Layers

private struct Starfield: View {
    @Environment(\.skin) private var skin
    @Environment(\.scenePhase) private var phase
    @AppStorage(Prefs.Key.starfield) private var animated = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / B.starfieldFPS, paused: !animated || phase != .active)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                for i in 0..<90 {
                    let sx = CGFloat((i * 7919) % 1000) / 1000 * size.width
                    let speed = 10 + Double((i * 31) % 40)
                    let sy = CGFloat((Double((i * 104_729) % 1000) / 1000 * size.height + t * speed).truncatingRemainder(dividingBy: size.height))
                    let r: CGFloat = i % 7 == 0 ? 1.6 : 0.8
                    ctx.fill(Path(ellipseIn: CGRect(x: sx, y: sy, width: r * 2, height: r * 2)), with: .color(skin.ink.ink.opacity(0.15 + Double(i % 5) * 0.08)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The moving scene. Reads the boss models while drawing, not in its body, so a streaming boss does not
/// re-evaluate anything but this Canvas, which redraws every frame anyway.
private struct BattleStage: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(\.scenePhase) private var phase
    let keys: [String]
    let battle: Battle
    let target: String?
    let typedLines: Int

    var body: some View {
        TimelineView(.animation(paused: phase != .active)) { tl in
            Canvas { ctx, size in
                battle.draw(&ctx, size, tl.date, skin: skin, bosses: bosses(), target: target, typedLines: typedLines)
            }
            .contentShape(Rectangle())
            .onTapGesture { p in
                if let k = battle.pick(at: p, among: keys) {
                    fights.select(k)
                    if let pos = battle.anim[k]?.pos { battle.burst(pos, skin.ink.primary, 14, speed: 160) }
                }
            }
        }
    }

    private func bosses() -> [BattleBoss] {
        keys.compactMap { k in
            guard let b = fights.boss(k)?.boss else { return nil }
            let face = Face(card: b.session, view: fights.session(k)?.view)
            let free = BossBars.manaFree(face.context)
            return BattleBoss(key: k, title: b.title, face: face, look: BossLook.of(face.state), objectives: b.objectives,
                              manaFree: free, manaLevel: free.map { BossBars.manaLevel(free: $0) } ?? .normal)
        }
    }
}

/// The target's voice: the streamed reply while it works, the full reply typed out after its attack, the
/// permission ask. The typewriter ticks only while it types.
private struct BattleDialogue: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String
    let battle: Battle
    @State private var typing = false
    @AppStorage(Prefs.Key.typeRate) private var rate = B.revealRate

    var body: some View {
        if let card = fights.boss(key)?.boss.session {
            let face = Face(card: card, view: fights.session(key)?.view)
            let full = Dialogue.text(face)
            let attack = battle.attacks[key]
            let col = skin.crab(BossLook.of(face.state))
            if !full.isEmpty {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !typing)) { tl in
                    let since = attack.map { tl.date.timeIntervalSince($0) - B.orbFlight } ?? .infinity
                    let streaming = face.state == .working
                    let reveal = !streaming && typing
                    // Hidden while the orb flies, then typed at the typewriter rate; live text while streaming.
                    if !reveal || since > 0 {
                        let shown = reveal ? Dialogue.visibleCount(total: full.count, elapsed: since, rate: rate) : full.count
                        box(face, full: String(full.prefix(shown)), streaming: streaming, glow: col.opacity(reveal && since < 0.4 ? 1 : 0.3), pop: reveal && since < 0.15 ? 1 + (0.15 - since) * 1.2 : 1)
                    }
                }
                .task(id: attack) {
                    guard attack != nil, face.state != .working else { typing = false; return }
                    typing = true
                    try? await Task.sleep(for: .seconds(B.orbFlight + Dialogue.revealDuration(total: full.count, rate: rate) + 0.2))
                    typing = false
                }
            }
        }
    }

    private func box(_ f: Face, full: String, streaming: Bool, glow: Color, pop: Double) -> some View {
        let needs = f.state == .needs
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(key) · " + skin.cased("Claude")).font(skin.font(.label, 10, .heavy)).foregroundColor(skin.crab(BossLook.of(f.state)))
                if streaming { Text("streaming…").font(skin.font(.label, 9)).opacity(0.5) }
            }
            Text(full).font(skin.font(.label, 14, .medium)).lineLimit(10)
        }
        .frame(maxWidth: 720, alignment: .leading)
        .padding(18)
        .background(RoundedRectangle(cornerRadius: skin.r(6)).fill(skin.ink.shade.opacity(0.85)).overlay(RoundedRectangle(cornerRadius: skin.r(6)).stroke(needs ? skin.ink.danger : skin.ink.ink, lineWidth: 3)))
        .glow(glow, 20)
        .scaleEffect(pop)
        .offset(y: 50)
        .allowsHitTesting(false)
    }
}

/// Warnings (amber) and errors (red) float at the top centre for a few seconds.
private struct BattleToasts: View {
    @Environment(\.skin) private var skin
    let battle: Battle

    var body: some View {
        VStack(spacing: 6) {
            ForEach(battle.toasts) { t in
                let c = t.isError ? skin.ink.danger : skin.ink.warn
                HStack(spacing: 8) {
                    Image(systemName: t.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    Text(t.key).font(skin.font(.code, 10, .heavy)).opacity(0.7)
                    Text(t.text).font(skin.font(.body, 12, .semibold)).lineLimit(2)
                }
                .foregroundColor(c)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(skin.ink.shade.opacity(0.88)).overlay(Capsule().stroke(c, lineWidth: 1.5)))
                .glow(c.opacity(0.6), 10)
                .frame(maxWidth: 640)
                .transition(.scale(scale: 1.25).combined(with: .opacity))
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 96)
        .allowsHitTesting(false)
    }
}

/// An error hits the player: the screen edge flashes red. Mounted only while it fades.
private struct EdgeFlash: View {
    @Environment(\.skin) private var skin
    let battle: Battle
    @State private var shown = false
    @State private var alpha = 0.0

    var body: some View {
        ZStack {
            if shown {
                Rectangle().strokeBorder(skin.ink.danger, lineWidth: 40).blur(radius: 30).opacity(alpha).allowsHitTesting(false)
            }
        }
        .onChange(of: battle.hits) { _, _ in
            shown = true; alpha = 1
            withAnimation(.easeOut(duration: 0.6)) { alpha = 0 }
            Task { try? await Task.sleep(for: .seconds(0.7)); shown = false }
        }
    }
}

// MARK: - Shake

private struct ShakeOffset { var x = 0.0, y = 0.0 }

extension View {
    /// A decaying jolt each time `battle.shakes` changes, animated without re-evaluating the content.
    fileprivate func shake(_ battle: Battle) -> some View {
        keyframeAnimator(initialValue: ShakeOffset(), trigger: battle.shakes) { content, v in
            content.offset(x: v.x, y: v.y)
        } keyframes: { _ in
            let p = battle.shakePower
            KeyframeTrack(\.x) {
                for i in 0..<8 { LinearKeyframe((i % 2 == 0 ? 1 : -1) * p * (1 - Double(i) / 8), duration: 0.045) }
                LinearKeyframe(0, duration: 0.05)
            }
            KeyframeTrack(\.y) {
                for i in 0..<8 { LinearKeyframe((i % 2 == 0 ? -0.7 : 0.7) * p * (1 - Double(i) / 8), duration: 0.045) }
                LinearKeyframe(0, duration: 0.05)
            }
        }
    }
}
