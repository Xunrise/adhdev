import ADHDevCore
import SwiftUI

// MARK: - Combo meter

/// The combo meter: 120 pt wide, ticks at the tier bounds, coloured by tier. Reads only the live round, which
/// changes about every poll, so it lives in its own view and the bars around it never redraw for it.
struct ComboMeterView: View {
    @Environment(BoardStore.self) private var store

    var body: some View {
        if let r = store.round {
            let tint = Skin.combo(ComboGauge.tint(tier: r.tier))
            let w = Tuning.Round.meterWidth
            HStack(spacing: 8) {
                Text(Skin.wording.combo).font(Skin.sans(9, .heavy)).textCase(.uppercase).opacity(0.6)
                ZStack(alignment: .leading) {
                    Capsule().fill(Skin.ink.opacity(0.08))
                    Capsule().fill(LinearGradient(colors: [Skin.blue, Skin.amber, Skin.amber, Skin.red], startPoint: .leading, endPoint: .trailing))
                        .frame(width: w * ComboGauge.fraction(r.meter)).glow(tint, 6)
                    ForEach(ComboGauge.tickOffsets(), id: \.self) { x in
                        Rectangle().fill(Skin.ink.opacity(0.4)).frame(width: 1, height: 8).offset(x: x)
                    }
                }
                .frame(width: w, height: 6)
                Text(ComboGauge.label(tier: r.tier)).font(Skin.sans(16, .black)).foregroundColor(tint)
                    .glow(tint, 8).fixedSize()
                    .contentTransition(.numericText()).animation(.spring(response: 0.3, dampingFraction: 0.4), value: r.tier)
                    .scaleEffect(r.tier >= 2 ? 1.1 : 1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Skin.card.opacity(0.6)).overlay(Capsule().stroke(tint.opacity(0.4))))
            .animation(.spring(response: 0.4, dampingFraction: 0.7), value: r.meter)
            .fixedSize()
        }
    }
}

// MARK: - Top bar

/// "PREP ROUND" before a round, "ROUND ON" (back into its fight) during one, with the combo meter beside it.
struct RoundControls: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav

    var body: some View {
        HStack(spacing: 10) {
            ComboMeterView()
            if let r = store.round {
                JuicyButton(color: Skin.red, lift: 1.06, radius: 14, action: { nav.go(r.fight.map(Screen.battle) ?? .prep) }) {
                    label(Skin.wording.roundOn, Skin.red)
                }
                .fixedSize()
            } else {
                JuicyButton(color: Skin.purple, lift: 1.06, radius: 14, action: { nav.go(.prep) }) {
                    label(Skin.wording.prepRound, Skin.purple, on: nav.screen == .prep)
                }
                .fixedSize()
            }
        }
    }

    private func label(_ text: String, _ color: Color, on: Bool = false) -> some View {
        Text(text).font(Skin.sans(12, .heavy)).textCase(.uppercase).foregroundColor(color)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(color.opacity(on ? 0.3 : 0.12)).overlay(Capsule().stroke(color.opacity(0.6))))
            .glow(color.opacity(on ? 0.8 : 0), 8)
            .contentShape(Capsule())
    }
}

// MARK: - Summary

/// The card after a round: each line of the breakdown counts up in turn, then the XP, what carries over and the
/// way on (break and prep, or prep). Covers the whole window, the battle included.
struct RoundSummaryOverlay: View {
    @Environment(RoundStore.self) private var rounds

    var body: some View {
        ZStack {
            if let r = rounds.summary {
                Skin.card.opacity(0.65).ignoresSafeArea().transition(.opacity)
                RoundSummaryCard(record: r).id(r.id).transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: rounds.summary?.id)
    }
}

private struct RoundSummaryCard: View {
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    let record: RoundRecord
    @State private var t = 0.0

    var body: some View {
        let lines = RoundSummary.lines(record, words: Skin.wording)
        let total = RoundSummary.progress(line: lines.count, at: t)
        let carry = record.carry.map(\.key)
        VStack(alignment: .leading, spacing: 10) {
            Text(record.completed ? Skin.wording.roundComplete : Skin.wording.roundAbandoned).font(Skin.mono(26, .black)).textCase(.uppercase)
                .foregroundColor(record.completed ? Skin.green : Skin.red)
            ForEach(Array(lines.enumerated()), id: \.element.id) { i, line in
                let p = RoundSummary.progress(line: i, at: t)
                HStack(alignment: .firstTextBaseline) {
                    Text(line.label).font(Skin.sans(11, .heavy)).textCase(.uppercase).frame(width: 96, alignment: .leading)
                    Text(line.detail).font(Skin.sans(11)).opacity(0.6).lineLimit(1)
                    Spacer()
                    Text(line.text(progress: p)).font(Skin.sans(14, .black))
                }
                .opacity(0.25 + 0.75 * p)
            }
            Divider().overlay(Skin.ink.opacity(0.2))
            HStack {
                Text(Skin.wording.xp).font(Skin.sans(14, .heavy)).textCase(.uppercase).opacity(0.6)
                Spacer()
                Text("+\(Int((Double(record.xp) * total).rounded()))").font(Skin.mono(44, .black))
                    .foregroundStyle(LinearGradient(colors: [Skin.blue, Skin.purple, Skin.red], startPoint: .leading, endPoint: .trailing))
                    .glow(Skin.purple, 14)
            }
            if !carry.isEmpty {
                Text("Carrying over: \(carry.joined(separator: ", "))").font(Skin.sans(10)).opacity(0.6)
            }
            HStack {
                Spacer()
                if record.completed, let b = store.breakOffer ?? store.focus?.last?.breakMin {
                    NavButton(label: Skin.wording.breakAndPrep(b)) { Task { await rounds.breakAndPrep(breakMin: b) } }
                } else {
                    NavButton(label: Skin.wording.prepNextRound) { Task { await rounds.breakAndPrep(breakMin: nil) } }
                }
                NavButton(label: "Close") { rounds.summary = nil }
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 16).fill(Skin.card.opacity(0.94)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Skin.purple.opacity(0.6), lineWidth: 2)))
        .glow(Skin.purple.opacity(0.5), 30)
        .task {
            // One timer for the card, running only until the count is done.
            let end = RoundSummary.duration(lines: lines.count + 1)
            let start = Date()
            var lastTick = -1
            while !Task.isCancelled, t < end {
                t = min(end, Date().timeIntervalSince(start))
                let step = Int(t * 10)
                if step != lastTick, step % 3 == 0 { Sound.tick(.roundTick, min(1, t / end)); lastTick = step }
                try? await Task.sleep(for: .milliseconds(33))
            }
            t = end
            if record.xp > 0 { Haptics.thud() }
        }
    }
}
