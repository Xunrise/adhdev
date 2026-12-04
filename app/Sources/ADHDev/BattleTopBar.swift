import ADHDevCore
import SwiftUI

/// The fight's top bar: the focus dock, the combo meter, one tab per boss and Leave.
struct BattleTopBar: View {
    @Environment(\.skin) private var skin
    let keys: [String]
    let target: String?
    let leave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            FocusDock()
            ComboMeterView()
            ForEach(keys, id: \.self) { BossTab(key: $0, selected: $0 == target) }
            Spacer(minLength: 8)
            SkinToggle()
            NavButton(label: skin.wording.leaveFight, action: leave)
        }
    }
}

/// One boss: its key and state. It pulses while the boss needs you; a click selects it.
private struct BossTab: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(\.scenePhase) private var phase
    let key: String
    let selected: Bool

    var body: some View {
        if let m = fights.boss(key) {
            let state = Face(card: m.boss.session, view: fights.session(key)?.view).state
            let look = BossLook.of(state)
            let pill = skin.tone(look.pill)
            let needs = state == .needs
            let tint = needs ? skin.ink.danger : selected ? skin.ink.primary : skin.ink.ink.opacity(0.35)
            Button { fights.select(key) } label: {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !needs || phase != .active)) { tl in
                    let pulse = needs ? 0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 5) : 0
                    HStack(spacing: 8) {
                        Circle().fill(pill.text).frame(width: 7, height: 7)
                        Text(key).font(skin.font(.code, 12, .black))
                        Text(skin.cased(skin.wording.state(state))).font(skin.font(.label, 9, .heavy)).foregroundColor(pill.text)
                        if let p = m.boss.phase { Text(skin.cased(skin.wording.phases[p] ?? "")).font(skin.font(.label, 9, .heavy)).opacity(skin.dim(0.6)) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(selected ? tint.opacity(0.12) : skin.ink.ink.opacity(0.04))
                        .overlay(Capsule().stroke(tint.opacity(needs ? 0.5 + 0.5 * pulse : 1), lineWidth: selected || needs ? 2 : 1)))
                    .glow(needs ? skin.ink.danger.opacity(0.3 + 0.4 * pulse) : .clear, 10)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}
