import ADHDevCore
import SwiftUI

/// Column 3: how long, what it is worth (a receipt) and the Start button, pinned to the bottom.
struct PrepRoundColumn: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    @Environment(Navigator.self) private var nav
    @AppStorage(Prefs.Key.presets) private var presets = Prefs.defaultPresets

    var body: some View {
        VStack(spacing: 12) {
            ScrollView { Panel(skin.wording.round) { length; receipt }.padding(.vertical, 2) }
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
                Chip(label: "−5", on: false, color: skin.ink.good) { store.focusLength = FocusTimer.clamp(minutes - Tuning.Focus.step) }
                Text("\(minutes) min").font(skin.font(.label, 12, .heavy)).frame(maxWidth: .infinity)
                Chip(label: "+5", on: false, color: skin.ink.good) { store.focusLength = FocusTimer.clamp(minutes + Tuning.Focus.step) }
            }
        }
    }

    private func preset(_ m: Int, on: Bool) -> some View {
        JuicyButton(color: skin.ink.good, lift: 1.05, radius: 10, action: { store.focusLength = m }) {
            VStack(spacing: 1) {
                Text("\(m)").font(skin.font(.numeral, 20, .black))
                Text("min").font(skin.font(.label, 9, .heavy)).textCase(skin.caps)
                if let name = skin.wording.presetCaption(m) { Text(name).font(skin.font(.body, 10)).opacity(skin.dim(0.75)) }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .foregroundColor(on ? skin.ink.shade : skin.ink.good)
            .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(on ? skin.ink.good : skin.ink.good.opacity(0.1))
                .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.good.opacity(0.5))))
            .glow(on ? skin.ink.good : .clear, 8)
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
        let w = skin.wording
        return VStack(alignment: .leading, spacing: 5) {
            Text(skin.cased(w.xp) + " · " + w.roundPreviewNote).font(skin.font(.label, 9, .heavy)).opacity(skin.dim(0.5))
            line(w.receiptBase, "\(Int(est.base))")
            line(w.sumBounties + (lineup.isEmpty ? "" : " · \(lineup.count)"), "\(Int(plain.bounties))")
            if extra > 0 { line("\(w.objectivesBonus) · \(n)", "+\(extra)") }
            if clears > 0 { line("\(w.phaseClear(Tuning.phaseClearXP)) × \(clears)", "+\(clears * Tuning.phaseClearXP)") }
            line(w.sumPrep, "+\(Int(est.prep))")
            line(w.sumSweep, String(format: "×%.2f", est.sweep), faint: true)
            Divider().overlay(skin.ink.ink.opacity(0.2))
            line(w.receiptTier1, "\(est.total(tier: 1))", strong: true)
            line(w.receiptTier3, "\(est.total(tier: 3))", strong: true)
        }
    }

    private func line(_ label: String, _ value: String, strong: Bool = false, faint: Bool = false) -> some View {
        HStack {
            Text(label).font(skin.font(.label, 11, strong ? .heavy : .regular))
            Spacer()
            Text(value).font(skin.font(.label, strong ? 14 : 11, strong ? .black : .regular)).foregroundColor(strong ? skin.ink.xp : skin.ink.ink)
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
            JuicyButton(color: skin.ink.xp, lift: 1.03, radius: 14, action: { Task { await rounds.startRound(minutes: minutes) } }) {
                Text(skin.wording.startRound + " ⌘⏎").lineLimit(1).minimumScaleFactor(0.7).font(skin.font(.label, 13, .black)).textCase(skin.caps)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .foregroundColor(skin.ink.shade)
                    .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.xp))
                    .glow(skin.ink.xp.opacity(0.5), 12)
                    .contentShape(Rectangle())
            }
            .opacity(state.enabled ? 1 : 0.3).allowsHitTesting(state.enabled)
            // keyboardShortcut only fires on a real Button, so a hidden one carries ⌘⏎
            .background(Button("") { if state.enabled { Task { await rounds.startRound(minutes: minutes) } } }.keyboardShortcut(.return, modifiers: .command).opacity(0))
            Text(caption(state, minutes)).font(skin.font(.label, 10)).foregroundColor(state.enabled ? skin.ink.ink : skin.ink.warn).opacity(state.enabled ? 0.6 : 1)
        }
    }

    private func caption(_ state: PrepStart.State, _ minutes: Int) -> String {
        switch state {
        case .ready(let b, let c):
            skin.wording.startWill(b, c, minutes) + {
                let g = Workflow.nextGates(rounds.lineup.map { rounds.item(of: $0.key)?.phase }).map { skin.wording.gates[$0] ?? "" }
                return g.isEmpty ? "" : " · next gates: " + g.joined(separator: ", ")
            }()
        case .disabled(.emptyLineup): skin.wording.startWhyEmpty
        case .disabled(.roundRunning): skin.wording.roundRunning
        case .disabled(.starting): skin.wording.startWhyStarting
        }
    }
}
