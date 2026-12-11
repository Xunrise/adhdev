import ADHDevCore
import SwiftUI

/// Column 3: how long, what it is worth (a receipt) and the Start button, pinned to the bottom.
struct PrepRoundColumn: View {
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    @Environment(Navigator.self) private var nav
    @AppStorage(Prefs.Key.presets) private var presets = Prefs.defaultPresets

    var body: some View {
        VStack(spacing: 12) {
            ScrollView { Panel(Skin.wording.round) { length; receipt }.padding(.vertical, 2) }
            startBar
        }
        .onChange(of: nav.listCommand) { _, c in
            guard !nav.picking, nav.pane == .main, nav.prepColumn == .round, case .local(let k) = c.action else { return }
            key(k)
        }
    }

    /// Keys while the round column has the keyboard: h/l length preset, +/- 5 minutes, ⏎ start.
    private func key(_ k: String) {
        let m = store.focusLength, ps = Prefs.presets(presets)
        switch k {
        case "l": store.focusLength = ps.first { $0 > m } ?? ps.last ?? m
        case "h": store.focusLength = ps.last { $0 < m } ?? ps.first ?? m
        case "+", "=": store.focusLength = FocusTimer.clamp(m + Tuning.Focus.step)
        case "-": store.focusLength = FocusTimer.clamp(m - Tuning.Focus.step)
        case "⏎":
            let state = PrepStart.state(lineup: rounds.lineup.count, claude: rounds.lineup.filter(\.agent).count, roundRunning: store.round != nil, starting: rounds.starting)
            if state.enabled { Task { await rounds.startRound(minutes: m) } } else { Sound.release(0.3) }
        default: return
        }
        Sound.click()
    }

    // MARK: length

    private var length: some View {
        let minutes = store.focusLength
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Prefs.presets(presets), id: \.self) { m in preset(m, on: minutes == m) }
            }
            HStack(spacing: 6) {
                Chip(label: "−5", on: false, color: Skin.green) { store.focusLength = FocusTimer.clamp(minutes - Tuning.Focus.step) }
                Text("\(minutes) min").font(Skin.sans(12, .heavy)).frame(maxWidth: .infinity)
                Chip(label: "+5", on: false, color: Skin.green) { store.focusLength = FocusTimer.clamp(minutes + Tuning.Focus.step) }
            }
        }
    }

    private func preset(_ m: Int, on: Bool) -> some View {
        JuicyButton(color: Skin.green, lift: 1.05, radius: 10, action: { store.focusLength = m }) {
            VStack(spacing: 1) {
                Text("\(m)").font(Skin.mono(20, .black))
                Text("min").font(Skin.sans(9, .heavy)).textCase(.uppercase)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .foregroundColor(on ? Skin.onAccent : Skin.green)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Skin.green : Skin.green.opacity(0.1))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Skin.green.opacity(0.5))))
            .glow(on ? Skin.green : .clear, 8)
            .contentShape(Rectangle())
        }
    }

    // MARK: receipt

    private var receipt: some View {
        let minutes = store.focusLength
        let lineup = rounds.lineup
        let clears = Workflow.clears(lineup.map { rounds.item(of: $0.key)?.phase })
        let est = RewardPreview.estimate(lineup.map { .init(solo: !$0.agent, objectives: $0.objectives) }, minutes: minutes, prep: rounds.prepPending, clears: clears)
        let plain = RewardPreview.estimate(lineup.map { .init(solo: !$0.agent, objectives: false) }, minutes: minutes, prep: 0)
        let extra = Int(est.bounties - plain.bounties) - clears * Tuning.phaseClearXP, n = lineup.filter(\.objectives).count
        let w = Skin.wording
        return VStack(alignment: .leading, spacing: 5) {
            Text((w.xp).uppercased() + " · " + w.roundPreviewNote).font(Skin.sans(9, .heavy)).opacity(0.5)
            line(w.receiptBase, "\(Int(est.base))")
            line(w.sumBounties + (lineup.isEmpty ? "" : " · \(lineup.count)"), "\(Int(plain.bounties))")
            if extra > 0 { line("\(w.objectivesBonus) · \(n)", "+\(extra)") }
            if clears > 0 { line("\(w.phaseClear(Tuning.phaseClearXP)) × \(clears)", "+\(clears * Tuning.phaseClearXP)") }
            line(w.sumPrep, "+\(Int(est.prep))")
            line(w.sumSweep, String(format: "×%.2f", est.sweep), faint: true)
            Divider().overlay(Skin.ink.opacity(0.2))
            line(w.receiptTier1, "\(est.total(tier: 1))", strong: true)
            line(w.receiptTier3, "\(est.total(tier: 3))", strong: true)
        }
    }

    private func line(_ label: String, _ value: String, strong: Bool = false, faint: Bool = false) -> some View {
        HStack {
            Text(label).font(Skin.sans(11, strong ? .heavy : .regular))
            Spacer()
            Text(value).font(Skin.sans(strong ? 14 : 11, strong ? .black : .regular)).foregroundColor(strong ? Skin.purple : Skin.ink)
                .contentTransition(.numericText()).animation(.spring, value: value)
        }
        .opacity(faint ? 0.6 : 1)
    }

    // MARK: start

    private var startBar: some View {
        let claude = rounds.lineup.filter(\.agent).count
        let state = PrepStart.state(lineup: rounds.lineup.count, claude: claude, roundRunning: store.round != nil, starting: rounds.starting)
        let minutes = store.focusLength
        return VStack(alignment: .leading, spacing: 6) {
            JuicyButton(color: Skin.purple, lift: 1.03, radius: 14, action: { Task { await rounds.startRound(minutes: minutes) } }) {
                Text(Skin.wording.startRound + " ⌘⏎").lineLimit(1).minimumScaleFactor(0.7).font(Skin.sans(13, .black)).textCase(.uppercase)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .foregroundColor(Skin.onAccent)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Skin.purple))
                    .glow(Skin.purple.opacity(0.5), 12)
                    .contentShape(Rectangle())
            }
            .opacity(state.enabled ? 1 : 0.3).allowsHitTesting(state.enabled)
            // keyboardShortcut only fires on a real Button, so a hidden one carries ⌘⏎
            .background(Button("") { if state.enabled { Task { await rounds.startRound(minutes: minutes) } } }.keyboardShortcut(.return, modifiers: .command).opacity(0))
            Text(caption(state, minutes)).font(Skin.sans(10)).foregroundColor(state.enabled ? Skin.ink : Skin.amber).opacity(state.enabled ? 0.6 : 1)
        }
    }

    private func caption(_ state: PrepStart.State, _ minutes: Int) -> String {
        switch state {
        case .ready(let b, let c):
            Skin.wording.startWill(b, c, minutes) + {
                let g = Workflow.nextGates(rounds.lineup.map { rounds.item(of: $0.key)?.phase }).map { Skin.wording.gates[$0] ?? "" }
                return g.isEmpty ? "" : " · next gates: " + g.joined(separator: ", ")
            }()
        case .disabled(.emptyLineup): Skin.wording.startWhyEmpty
        case .disabled(.roundRunning): Skin.wording.roundRunning
        case .disabled(.starting): Skin.wording.startWhyStarting
        }
    }
}
