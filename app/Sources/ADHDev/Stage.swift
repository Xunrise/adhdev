import ADHDevCore
import SwiftUI

private typealias B = Tuning.Battle

/// The middle column: the background, the moving scene and the teaser of the target's last reply. It reports where
/// it sits in the "fight" space so effects can start and land in the right place.
struct StageView: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(\.scenePhase) private var phase
    let keys: [String]
    let battle: Battle
    let target: String?
    let ui: FightUI
    /// The Reader's tab: the chat already shows the latest reply, so the teaser stays away from it.
    let readerTab: ReaderTab

    var body: some View {
        ZStack {
            StageBackground(battle: battle, count: keys.count)
            TimelineView(.animation(paused: phase != .active)) { tl in
                Canvas { ctx, size in
                    battle.draw(&ctx, size, tl.date, skin: skin, bosses: bosses(), target: target)
                }
                .contentShape(Rectangle())
                .onContinuousHover { p in
                    switch p {
                    case .active(let at): battle.hover = at
                    case .ended: battle.hover = nil
                    }
                }
                .onTapGesture { p in
                    if let k = battle.pick(at: p) {
                        fights.select(k)
                        if let pos = battle.anim[k]?.pos { battle.burst(pos, skin.ink.primary, 14, speed: 160) }
                    }
                }
            }
            if !ui.reading, readerTab != .thread, let target { TeaserHost(keys: keys, target: target, ui: ui) }
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("fight")).origin } action: { battle.stageOrigin = $0 }
        .shake(battle)
        .clipShape(Rectangle())
    }

    private func bosses() -> [BattleBoss] {
        keys.compactMap { k in
            guard let b = fights.boss(k)?.boss else { return nil }
            let face = Face(card: b.session, view: fights.session(k)?.view)
            let free = BossBars.manaFree(face.context)
            return BattleBoss(key: k, title: b.title, face: face, look: BossLook.of(face.state), objectives: b.objectives,
                              manaFree: free, manaLevel: free.map { BossBars.manaLevel(free: $0) } ?? .normal, phase: b.phase, pr: b.pr)
        }
    }
}

/// The stage's backdrop, 15 fps, inside the stage only. The skin picks it.
struct StageBackground: View {
    @Environment(\.skin) private var skin
    let battle: Battle
    let count: Int
    @Environment(\.scenePhase) private var phase
    @AppStorage(Prefs.Key.starfield) private var animated = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / B.starfieldFPS, paused: !animated || phase != .active)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                if skin.id == .cozy {
                    let boost = battle.tuckedAt.map { max(0, 1 - tl.date.timeIntervalSince($0) / Tuning.Cozy.lampFade) } ?? 0
                    Room.draw(&ctx, size, count: count, t: t, skin: skin, lamp: boost)
                    return
                }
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

// MARK: - Teaser

/// Places the target's teaser under its boss (at its resting spot, not its sway), clamped inside the stage. Hidden in
/// the strip, where the Reader is beside it.
private struct TeaserHost: View {
    @Environment(\.skin) private var skin
    let keys: [String]
    let target: String
    let ui: FightUI

    var body: some View {
        GeometryReader { geo in
            let slots = StageLayout.slots(size: geo.size, count: keys.count, avoidWindow: skin.id != .neon)
            if StageLayout.mode(width: geo.size.width) == .row, let i = keys.firstIndex(of: target), slots.indices.contains(i) {
                let slot = slots[i]
                let tw = min(320, geo.size.width - 16)
                let x = min(max(slot.center.x, tw / 2 + 8), geo.size.width - tw / 2 - 8)
                Teaser(key: target, ui: ui)
                    .frame(width: tw)
                    .offset(x: x - tw / 2, y: slot.center.y + slot.size.height / 2 + 14)
            }
        }
    }
}

/// At most three lines of the target's latest reply, with what is in it and a way into the Reader.
struct Teaser: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String
    let ui: FightUI

    var body: some View {
        if let card = fights.boss(key)?.boss.session {
            let face = Face(card: card, view: fights.session(key)?.view)
            let spoken = Dialogue.spoken(face.segments)
            let text = !spoken.isEmpty ? spoken : face.state == .needs ? "Permission needed: " + (face.permission?.title ?? "") : ""
            if !text.isEmpty {
                let needs = face.state == .needs
                let badges = MD.badges(text)
                let tint = needs ? skin.ink.danger : skin.crab(BossLook.of(face.state))
                Button { ui.reading.toggle() } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(key) · " + skin.cased("Claude")).font(skin.font(.label, 10, .heavy)).foregroundColor(tint)
                        Text(MD.plain(text)).font(skin.font(.body, 13, .medium)).lineLimit(Tuning.Reader.teaserLines).multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if badges.questions > 0 { badge("\(badges.questions) question\(badges.questions == 1 ? "" : "s")", skin.ink.boss) }
                            badge("\(badges.words) words", skin.ink.muted)
                            if badges.hasCode { badge("code", skin.ink.primary) }
                            Spacer(minLength: 0)
                            Text(skin.wording.readAll).font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.shade.opacity(0.85)).overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(tint, lineWidth: 2.5)))
                    .glow(tint.opacity(0.3), 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func badge(_ s: String, _ c: Color) -> some View {
        Text(s).font(skin.font(.label, 9, .heavy)).foregroundColor(c).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(c.opacity(0.15)))
    }
}

// MARK: - Effects overlay

/// Mounts the overlay only while effects are alive, so an idle fight draws nothing for it.
struct FXHost: View {
    let battle: Battle

    var body: some View {
        if battle.fxCount > 0 { FXOverlay(battle: battle) }
    }
}

/// Letters, sparks and pops in the "fight" space: full-screen, so a letter starts at the input and crosses column
/// boundaries without being clipped.
private struct FXOverlay: View {
    @Environment(\.skin) private var skin
    @Environment(\.scenePhase) private var phase
    let battle: Battle

    var body: some View {
        TimelineView(.animation(paused: phase != .active)) { tl in
            Canvas { ctx, size in battle.drawFX(&ctx, size, tl.date, skin: skin) }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Toasts, flash, shake

/// Warnings (amber) and errors (red) float at the top centre for a few seconds.
struct BattleToasts: View {
    @Environment(\.skin) private var skin
    let battle: Battle

    var body: some View {
        VStack(spacing: 6) {
            ForEach(battle.toasts) { t in
                let c = t.isError ? skin.ink.danger : skin.ink.warn
                HStack(spacing: 8) {
                    Image(systemName: t.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    Text(t.key).font(skin.font(.code, 10, .heavy)).opacity(skin.dim(0.7))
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
        .padding(.top, 80)
        .allowsHitTesting(false)
    }
}

/// An error hits the player, or a boss starts needing you: the screen edge flashes red. Mounted only while it fades.
struct EdgeFlash: View {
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
