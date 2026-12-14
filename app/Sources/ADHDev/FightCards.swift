import ADHDevCore
import SwiftUI

/// The running fights in the top bar. A change in one fight's boss redraws only that card.
struct FightCards: View {
    @Environment(FightStore.self) private var fights

    var body: some View {
        if !fights.fights.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(fights.fights) { FightCard(fight: $0) } }
            }
            .frame(maxWidth: 560).fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// One fight: a mini crab per boss with its key, HP and mana. Red and glowing when a boss needs you; click to jump in.
struct FightCard: View {
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    let fight: FightInfo

    var body: some View {
        let models = fight.keys.compactMap { fights.boss($0) }
        let needs = models.contains { $0.boss.session.state == .needs }
                Button { nav.go(.battle(fight.id)) } label: {
            HStack(spacing: 10) {
                ForEach(models) { BossMini(model: $0) }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(needs ? Skin.red.opacity(0.1) : Skin.card, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
            .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(needs ? Skin.red : Skin.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Skin.radiusLg))
        }
        .buttonStyle(.plain)
        .help(models.map { "\($0.key) · \($0.boss.title)" }.joined(separator: "\n"))
    }
}

/// Reads its own boss only.
private struct BossMini: View {
    let model: BossModel

    var body: some View {
        let b = model.boss
        HStack(spacing: 6) {
            MiniBoss(state: b.session.state, phase: b.phase).frame(width: 26, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(b.key).font(Skin.mono(9, .semibold)).foregroundStyle(Skin.soft)
                HPBar(objectives: b.objectives, width: 30)
                ManaBar(context: b.session.context, width: 30)
            }
        }
    }
}
