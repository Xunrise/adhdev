import DashCore
import SwiftUI

/// Prep the next round in three steps (pick, line up, start) with Quick Look on any item. Active prep time (this
/// screen visible, app active, input in the last 20 s) is reported by the `RoundStore`. The keys live here:
/// `/` search, ↑↓ walk the list, ⏎ add, ⎵ Quick Look, Esc closes it, ⌘⏎ starts.
struct PrepScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    @Environment(Navigator.self) private var nav
    /// Where external items are mirrored, new goals are invented and the quest giver works.
    @AppStorage("prepProject") private var project = ""
    @State private var query = ""
    @State private var account: String?
    @State private var lateOnly = false
    @State private var selected: String?
    /// The ref Quick Look shows.
    @State private var look: String?
    /// Objectives ticked in Quick Look, per ref, until the item joins the lineup.
    @State private var picks: [String: [String]] = [:]
    @FocusState private var focus: PrepFocus?

    var body: some View {
        let groups = self.groups()
        let list = PrepPick.flat(groups)
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                header
                steps
                HStack(alignment: .top, spacing: 14) {
                    PrepPickColumn(groups: groups, project: project, query: $query, account: $account, lateOnly: $lateOnly, selected: $selected, focus: $focus,
                                   onStep: { step($0, list) }, onAdd: { add($0, list) }, onLook: { look = $0; focus = .keys })
                    PrepLineupColumn(project: $project).keySelected(nav.prepColumn == .lineup && nav.pane == .main, radius: 14)
                    PrepRoundColumn().frame(width: 250).keySelected(nav.prepColumn == .round && nav.pane == .main, radius: 14)
                }
            }
            .padding(20)
            if let e = list.first(where: { $0.item.ref == look }) {
                QuickLook(entry: e, canAdd: e.item.ticket != nil || !project.isEmpty, position: (list.firstIndex { $0.item.ref == e.item.ref } ?? 0, list.count),
                          picked: Binding(get: { picks[e.item.ref] ?? [] }, set: { picks[e.item.ref] = $0 }),
                          canSplit: !project.isEmpty || e.item.ref.hasPrefix("cockpit:"),
                          onAdd: { add(e, list) }, onSplit: { split(e) }, onClose: { look = nil })
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: look)
        .focusable().focused($focus, equals: .keys).focusEffectDisabled()
        .onKeyPress(phases: .down) { key($0, list) }
        .onChange(of: nav.listCommand) { _, c in
            // ⏎ reaches `key` itself; j/k/gg/G/⌃d/⌃u arrive here.
            guard !nav.picking, nav.pane == .main, nav.prepColumn == .pick else { return }
            switch c.action {
            case .move(.by(let n)): step(n, list)
            case .move(let m): selected = ListNav.apply(m, from: selected, in: list.map(\.id)); if look != nil { look = selected }
            case .local("!"): lateOnly.toggle()
            case .local(let k) where k == "h" || k == "l":
                // nil is the ALL chip
                let chips: [String?] = [nil] + PrepPick.accounts(board: store.board)
                let i = chips.firstIndex(of: account) ?? 0
                account = chips[(i + (k == "l" ? 1 : -1) + chips.count) % chips.count]
            default: break
            }
        }
        .onAppear { focus = .keys }
        .task { await rounds.reportPrep(readOnly: true) }
        .onDisappear { Task { await rounds.reportPrep() } }
        #if DEBUG
        .task { await debugSetup() }
        #endif
    }

    private func groups() -> [PrepPick.Group] {
        PrepPick.groups(board: store.board, query: query, account: account, lateOnly: lateOnly, excluding: Set(rounds.lineup.map(\.key)))
    }

    #if DEBUG
    /// For snapshots without clicking: `COCKPIT_PREP_LINEUP=<n>` puts the first n ticket items in the lineup (local only,
    /// nothing is posted) and `COCKPIT_PREP_LOOK=<i>` or `t<n>` opens Quick Look on the i-th item (the n-th ticket item) of the Pick list.
    private func debugSetup() async {
        let env = ProcessInfo.processInfo.environment
        guard env["COCKPIT_PREP_LINEUP"] != nil || env["COCKPIT_PREP_LOOK"] != nil else { return }
        try? await Task.sleep(for: .seconds(2))
        if let n = env["COCKPIT_PREP_LINEUP"].flatMap(Int.init) {
            for (i, e) in PrepPick.flat(groups()).filter({ $0.item.ticket != nil }).prefix(n).enumerated() {
                rounds.add(e.item.ticket ?? "", title: e.item.title, agent: i % 3 != 2)
            }
        }
        if let v = env["COCKPIT_PREP_LOOK"] {
            // "t<n>": the n-th item that has a ticket; "<i>": the i-th item.
            let list = PrepPick.flat(groups())
            let pick = v.hasPrefix("t") ? list.filter { $0.item.ticket != nil }[safe: Int(v.dropFirst()) ?? 0] : list[safe: Int(v) ?? 0]
            if let e = pick { selected = e.item.ref; look = selected }
        }
    }
    #endif

    // MARK: keys and actions

    private func key(_ p: KeyPress, _ list: [Entry]) -> KeyPress.Result {
        guard p.modifiers.isEmpty else { return .ignored }
        switch p.key {
        case .upArrow: step(-1, list)
        case .downArrow: step(1, list)
        case .return:
            guard let e = list.first(where: { $0.item.ref == (look ?? selected) }) else { return .ignored }
            add(e, list)
        case .space:
            if look != nil { look = nil } else if let s = selected, list.contains(where: { $0.item.ref == s }) { look = s } else { return .ignored }
        case .escape:
            guard look != nil else { return .ignored }
            look = nil
        default:
            guard p.characters == "/" else { return .ignored }
            focus = .search
        }
        return .handled
    }

    /// ↑↓ move the selection; with Quick Look open they step it through the list.
    private func step(_ by: Int, _ list: [Entry]) {
        selected = PrepPick.move(from: look ?? selected, in: list, by: by)
        if look != nil { look = selected }
    }

    private func add(_ e: Entry, _ list: [Entry]) {
        guard e.item.ticket != nil || !project.isEmpty else { return }
        let ref = e.item.ref, next = PrepPick.after(removing: ref, in: list)
        if selected == ref { selected = next }
        if look == ref { look = next }
        let focus = picks[ref] ?? []
        Task { await rounds.pick(e, project: project, focus: focus) }
    }

    private func split(_ e: Entry) {
        let p = project.isEmpty ? e.project : project
        guard !p.isEmpty else { return }
        project = p
        look = nil
        let what = e.item.ticket.map { "\($0) \"\(e.item.title)\"" } ?? "\"\(e.item.title)\""
        Task { await rounds.askQuestGiver("Split \(what) into smaller steps that each fit one round.", project: p, minutes: store.focusLength) }
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(skin.wording.prepTheRound).font(skin.font(.numeral, 20, .black)).textCase(skin.caps)
            Text(skin.wording.prepXp(rounds.prepPending)).font(skin.font(.label, 12, .black)).textCase(skin.caps).foregroundColor(skin.ink.xp)
                .contentTransition(.numericText()).animation(.spring, value: rounds.prepPending)
            Text(skin.wording.prepNote(rounds.prepMinutes)).font(skin.font(.label, 10)).opacity(skin.dim(0.6))
            Spacer()
            BreakBanner()
        }
    }

    private var steps: some View {
        let w = skin.wording, started = !rounds.lineup.isEmpty
        return HStack(spacing: 10) {
            step("1", w.stepPick, on: !started, done: started)
            Text("›").opacity(skin.dim(0.35))
            step("2", w.stepLineUp, on: started, done: false)
            Text("›").opacity(skin.dim(0.35))
            step("3", w.stepStart, on: false, done: false)
        }
    }

    private func step(_ n: String, _ label: String, on: Bool, done: Bool) -> some View {
        HStack(spacing: 6) {
            Text(done ? "✓" : n).font(skin.font(.label, 10, .black)).frame(width: 18, height: 18)
                .foregroundColor(on ? skin.ink.shade : skin.ink.primary)
                .background(Circle().fill(on ? skin.ink.primary : skin.ink.primary.opacity(0.12)))
            Text(label).font(skin.font(.label, 11, on ? .heavy : .regular)).textCase(skin.caps).opacity(on ? 1 : 0.6)
        }
    }
}

/// The break on now: the countdown, while you prep the next round.
private struct BreakBanner: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store

    var body: some View {
        if let b = store.focus?.active, b.isBreak {
            HStack(spacing: 10) {
                Image(systemName: "cup.and.saucer.fill").foregroundColor(skin.ink.rest)
                Text(skin.wording.breakPrep).font(skin.font(.label, 11, .heavy))
                BreakCountdown(block: b)
            }
            .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(skin.ink.rest.opacity(0.1)).overlay(Capsule().stroke(skin.ink.rest.opacity(0.5))))
        }
    }
}

/// The only view here that reads the clock.
private struct BreakCountdown: View {
    @Environment(\.skin) private var skin
    @Environment(Clock.self) private var clock
    let block: ActiveBlock
    var body: some View {
        Text(Formatting.mmss(FocusTimer.remaining(block, now: clock.now))).font(skin.font(.numeral, 18, .black)).foregroundColor(skin.ink.rest)
            .contentTransition(.numericText(countsDown: true))
    }
}


#if DEBUG
private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif
