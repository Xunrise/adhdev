import ADHDevCore
import SwiftUI

/// The running fights in the top bar. A change in one fight's boss redraws only that card.
struct FightCards: View {
    @Environment(FightStore.self) private var fights

    var body: some View {
        if !fights.fights.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { ForEach(fights.fights) { FightCard(fight: $0) } }.padding(6)
            }
            .frame(maxWidth: 560).fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// One fight: a mini crab per boss with its key, HP and mana. Red and glowing when a boss needs you; click to jump in.
struct FightCard: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    let fight: FightInfo

    var body: some View {
        let models = fight.keys.compactMap { fights.boss($0) }
        let needs = models.contains { $0.boss.session.state == .needs }
        let tint = needs ? skin.ink.danger : skin.ink.boss
        JuicyButton(color: tint, lift: 1.06, radius: 10, action: { nav.go(.battle(fight.id)) }) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.shield.fill").font(skin.font(.body, 11)).foregroundColor(tint)
                ForEach(models) { BossMini(model: $0, among: models.map(\.key)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(tint.opacity(0.1))
                .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(tint.opacity(needs ? 0.9 : 0.4), lineWidth: needs ? 1.5 : 1)))
            .glow(needs ? skin.ink.danger.opacity(0.7) : .clear, 10)
            .contentShape(RoundedRectangle(cornerRadius: skin.r(10)))
        }
        .help(models.map { "\($0.key) · \($0.boss.title)" }.joined(separator: "\n"))
    }
}

/// Reads its own boss only.
private struct BossMini: View {
    @Environment(\.skin) private var skin
    let model: BossModel
    var among: [String] = []

    var body: some View {
        let b = model.boss
        VStack(spacing: 2) {
            MiniBoss(key: b.key, state: b.session.state, among: among, phase: b.phase).frame(width: 32, height: 22)
            Text(b.key).font(skin.font(.code, 8, .heavy))
            HPBar(objectives: b.objectives, width: 30)
            ManaBar(context: b.session.context, width: 30)
        }
    }
}
