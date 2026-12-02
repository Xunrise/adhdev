import DashCore
import SwiftUI

private extension ComboGauge.Tint {
    var color: Color {
        switch self {
        case .cyan: .cyan
        case .yellow: .yellow
        case .orange: .orange
        case .pink: .pink
        }
    }
}

// MARK: - Combo meter

/// The combo meter: 120 pt wide, ticks at the tier bounds, coloured by tier. Reads only the live round, which
/// changes about every poll, so it lives in its own view and the bars around it never redraw for it.
struct ComboMeterView: View {
    @Environment(BoardStore.self) private var store

    var body: some View {
        if let r = store.round {
            let tint = ComboGauge.tint(tier: r.tier).color
            let w = Tuning.Round.meterWidth
            HStack(spacing: 8) {
                Text("COMBO").font(.system(size: 9, weight: .heavy, design: .monospaced)).opacity(0.6)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.08))
                    Capsule().fill(LinearGradient(colors: [.cyan, .yellow, .orange, .pink], startPoint: .leading, endPoint: .trailing))
                        .frame(width: w * ComboGauge.fraction(r.meter)).shadow(color: tint, radius: 6)
                    ForEach(ComboGauge.tickOffsets(), id: \.self) { x in
                        Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 8).offset(x: x)
                    }
                }
                .frame(width: w, height: 6)
                Text(ComboGauge.label(tier: r.tier)).font(.system(size: 16, weight: .black, design: .monospaced)).foregroundColor(tint)
                    .shadow(color: tint, radius: 8).fixedSize()
                    .contentTransition(.numericText()).animation(.spring(response: 0.3, dampingFraction: 0.4), value: r.tier)
                    .scaleEffect(r.tier >= 2 ? 1.1 : 1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.6)).overlay(Capsule().stroke(tint.opacity(0.4))))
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
                JuicyButton(color: .pink, lift: 1.06, radius: 14, action: { nav.go(r.fight.map(Screen.battle) ?? .prep) }) {
                    label("⚔ ROUND ON", .pink)
                }
                .fixedSize()
            } else {
                JuicyButton(color: .purple, lift: 1.06, radius: 14, action: { nav.go(.prep) }) {
                    label("⚔ PREP ROUND", .purple, on: nav.screen == .prep)
                }
                .fixedSize()
            }
        }
    }

    private func label(_ text: String, _ color: Color, on: Bool = false) -> some View {
        Text(text).font(.system(size: 12, weight: .heavy, design: .monospaced)).foregroundColor(color)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(color.opacity(on ? 0.3 : 0.12)).overlay(Capsule().stroke(color.opacity(0.6))))
            .shadow(color: color.opacity(on ? 0.8 : 0), radius: 8)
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
                Color.black.opacity(0.65).ignoresSafeArea().transition(.opacity)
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
        let lines = RoundSummary.lines(record)
        let total = RoundSummary.progress(line: lines.count, at: t)
        let carry = record.carry.map(\.key)
        VStack(alignment: .leading, spacing: 10) {
            Text(record.completed ? "ROUND COMPLETE" : "ROUND ABANDONED").font(.system(size: 26, weight: .black, design: .monospaced))
                .foregroundColor(record.completed ? .green : Neon.red)
            ForEach(Array(lines.enumerated()), id: \.element.id) { i, line in
                let p = RoundSummary.progress(line: i, at: t)
                HStack(alignment: .firstTextBaseline) {
                    Text(line.label.uppercased()).font(.system(size: 11, weight: .heavy, design: .monospaced)).frame(width: 96, alignment: .leading)
                    Text(line.detail).font(.system(size: 11)).opacity(0.6).lineLimit(1)
                    Spacer()
                    Text(line.text(progress: p)).font(.system(size: 14, weight: .black, design: .monospaced))
                }
                .opacity(0.25 + 0.75 * p)
            }
            Divider().overlay(.white.opacity(0.2))
            HStack {
                Text("XP").font(.system(size: 14, weight: .heavy, design: .monospaced)).opacity(0.6)
                Spacer()
                Text("+\(Int((Double(record.xp) * total).rounded()))").font(.system(size: 44, weight: .black, design: .monospaced))
                    .foregroundStyle(LinearGradient(colors: [.cyan, .purple, .pink], startPoint: .leading, endPoint: .trailing))
                    .shadow(color: .purple, radius: 14)
            }
            if !carry.isEmpty {
                Text("Carrying over: \(carry.joined(separator: ", "))").font(.system(size: 10, design: .monospaced)).opacity(0.6)
            }
            HStack {
                Spacer()
                if record.completed, let b = store.breakOffer ?? store.focus?.last?.breakMin {
                    NavButton(label: "☕ \(b)-MIN BREAK & PREP") { Task { await rounds.breakAndPrep(breakMin: b) } }
                } else {
                    NavButton(label: "⚔ PREP NEXT ROUND") { Task { await rounds.breakAndPrep(breakMin: nil) } }
                }
                NavButton(label: "CLOSE") { rounds.summary = nil }
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.94)).overlay(RoundedRectangle(cornerRadius: 16).stroke(.purple.opacity(0.6), lineWidth: 2)))
        .shadow(color: .purple.opacity(0.5), radius: 30)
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
