import ADHDevCore
import SwiftUI

/// Column 2: the lineup (drag to reorder), inventing a goal, and the quest giver with its offers.
struct PrepLineupColumn: View {
    @Environment(RoundStore.self) private var rounds
    @Environment(FightStore.self) private var fights
    @Binding var project: String
    @State private var invent = ""
    @State private var pickingProject = false
    @State private var dropping = false
    @Environment(Navigator.self) private var nav
    /// The keyboard-selected slot.
    @State private var selected: String?
    @FocusState private var inventFocused: Bool
    @State private var askQuest = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Panel(Skin.wording.lineupTitle(rounds.lineup.count)) {
                    if rounds.lineup.isEmpty {
                        Text(Skin.wording.pickBossesHint).font(Skin.sans(11)).opacity(0.5)
                    } else {
                        Text(Skin.wording.dragHint).font(Skin.sans(9)).opacity(0.45)
                    }
                    ForEach(rounds.lineup) { slot($0) }
                    // Dropping below the last card moves a card to the end.
                    if rounds.lineup.count > 1 {
                        Color.clear.frame(height: 14).contentShape(Rectangle())
                            .dropDestination(for: String.self) { keys, _ in keys.first.map { rounds.move($0, before: nil) }; return true }
                    }
                    inventRow
                }
                QuestGiverPanel(project: project, focusTick: askQuest)
            }
            .padding(.top, 2).padding(.bottom, 16)
        }
        .frame(minWidth: 250)
        .onChange(of: nav.listCommand) { _, c in
            guard !nav.picking, nav.pane == .main, nav.prepColumn == .lineup else { return }
            key(c.action)
        }
    }

    /// Keys while the lineup has the keyboard: j/k select, J/K reorder, x remove, c Claude/solo, e ×1.25,
    /// i the invent field, q the quest giver.
    private func key(_ a: ListCommand.Action) {
        let keys = rounds.lineup.map(\.key)
        let current = selected.flatMap { keys.contains($0) ? $0 : nil } ?? keys.first
        switch a {
        case .move(let m): selected = ListNav.apply(m, from: selected, in: keys); Sound.hover(0)
        case .local("i"): inventFocused = true
        case .local("q"): askQuest += 1
        case .local(let k):
            guard let s = current, let i = keys.firstIndex(of: s) else { return }
            selected = s
            switch k {
            case "J": if i + 1 < keys.count { rounds.move(s, before: i + 2 < keys.count ? keys[i + 2] : nil) }
            case "K": if i > 0 { rounds.move(s, before: keys[i - 1]) }
            case "x": selected = ListNav.after(removing: s, in: keys); rounds.remove(s)
            case "c": rounds.toggleAgent(s)
            case "e": rounds.toggleObjectives(s)
            default: break
            }
        default: break
        }
    }

    /// The field gets a row of its own; the project and Add sit under it, so it never gets squeezed at 1100 wide.
    private var inventRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Invent a goal on the spot…", text: $invent).textFieldStyle(.plain).onSubmit(add).focused($inventFocused)
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Skin.ink.opacity(0.06)))
            HStack(spacing: 6) {
                NavButton(label: project.isEmpty ? ("Project…").uppercased() : "◆ \(project)", cased: false) { pickingProject = true }
                    .popover(isPresented: $pickingProject) { ProjectPicker(project: $project).padding(12).frame(width: 320) }
                Spacer(minLength: 0)
                NavButton(label: "+ Add", enabled: !invent.isEmpty && !project.isEmpty, action: add)
            }
        }
    }

    private func add() {
        let t = invent
        guard !t.isEmpty, !project.isEmpty else { return }
        invent = ""
        Task { await rounds.invent(t, project: project) }
    }

    /// "Build → next: Ship it", and a note: waiting for you, else the objectives so far.
    @ViewBuilder private func phaseLine(_ phase: Phase, _ item: Item?, key: String) -> some View {
        let w = Skin.wording, gate = Workflow.nextGate(after: phase)
        let o = fights.boss(key)?.boss.objectives
        let note = item?.ready == true ? "\((w.phases[phase] ?? "").lowercased()) waiting for you" : o.flatMap { $0.total > 0 ? "\($0.done)/\($0.total) objectives" : nil }
        VStack(alignment: .leading, spacing: 1) {
            Text((w.phases[phase] ?? "") + (gate.map { " → next: \(w.gates[$0] ?? "")" } ?? "")).font(Skin.sans(10, .heavy)).foregroundColor(Skin.blue)
            if let note { Text(note).font(Skin.sans(10)).foregroundColor(item?.ready == true ? Skin.amber : Skin.ink).opacity(item?.ready == true ? 1 : 0.6) }
        }
        .lineLimit(1)
    }

    private func slot(_ s: RoundStore.Slot) -> some View {
        let bounty = Int((s.agent ? Tuning.Round.bountyClaude : Tuning.Round.bountySolo) * (s.objectives ? Tuning.Round.objectivesBonus : 1))
        let item = rounds.item(of: s.key), phase = item?.phase
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("⋮⋮").font(Skin.sans(12, .heavy)).opacity(0.35)
                MiniBoss(state: s.agent ? .turn : .ended, phase: phase).frame(width: 32, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(Skin.sans(12, .semibold)).lineLimit(2)
                    HStack(spacing: 6) {
                        Text(s.key).font(Skin.mono(10, .heavy)).foregroundColor(Skin.amber)
                        Text((s.agent ? "Claude" : "solo") + " · +\(bounty)").font(Skin.sans(10)).opacity(0.6)
                        if !s.focus.isEmpty { Text("\(s.focus.count) to bring").font(Skin.sans(9, .heavy)).foregroundColor(Skin.amber) }
                    }
                    .lineLimit(1)
                    if let phase { phaseLine(phase, item, key: s.key) }
                }
                Spacer(minLength: 0)
                Chip(label: "✕", on: false, color: Skin.red) { rounds.remove(s.key) }
            }
            HStack(spacing: 6) {
                Chip(label: s.agent ? "🤖 Claude" : "✋ Solo", on: s.agent, color: s.agent ? Skin.amber : Skin.blue) { rounds.toggleAgent(s.key) }
                Chip(label: "×1.25", on: s.objectives, color: Skin.green) { rounds.toggleObjectives(s.key) }
                    .help(Skin.wording.objectivesBonus)
            }
            .padding(.leading, 20)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.ink.opacity(0.04)))
        .keySelected(selected == s.key)
        .draggable(s.key)
        .dropDestination(for: String.self) { keys, _ in keys.first.map { rounds.move($0, before: s.key) }; return true }
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }
}

// MARK: - Quest giver

/// The planning agent: talks through the next round and proposes quests and adventures to accept. Its
/// conversation is the shared Claude panel on the `quest:<project>` session.
private struct QuestGiverPanel: View {
    @Environment(FightStore.self) private var fights
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    let project: String
    /// Bumped by `q` to put the cursor in the reply field.
    var focusTick = 0

    var body: some View {
        let key = QuestGiver.key(project: project)
        VStack(alignment: .leading, spacing: 10) {
            ClaudePanel(key: key, title: (Skin.wording.questGiver).uppercased() + " · \(project.isEmpty ? "home" : project)", fightButtons: false,
                        focusTick: focusTick) { text in
                await rounds.askQuestGiver(text, project: project, minutes: store.focusLength)
            }
            .id(key)
            Offers(key: key, project: project)
        }
    }
}

private struct Offers: View {
    @Environment(FightStore.self) private var fights
    @Environment(RoundStore.self) private var rounds
    let key: String
    let project: String

    var body: some View {
        if let v = fights.session(key)?.view, !v.offers.isEmpty {
            // Half-written offers stream in while Claude works; only a finished turn can be accepted.
            let ready = v.state == .turn
            ForEach(v.offers, id: \.id) { o in
                switch o {
                case .quest(let q): QuestCard(quest: q, id: o.id, project: project, ready: ready)
                case .adventure(let a): AdventureCard(adventure: a, id: o.id, project: project, ready: ready)
                }
            }
        }
    }
}

private struct QuestCard: View {
    @Environment(RoundStore.self) private var rounds
    let quest: Quest
    let id: String
    let project: String
    let ready: Bool

    var body: some View {
        let done = rounds.accepted.contains(id)
        let needsProject = quest.key == nil && project.isEmpty
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("📜").font(Skin.sans(14))
                if let k = quest.key { Text(k).font(Skin.mono(10, .heavy)).foregroundColor(Skin.amber) }
                Text(quest.title).font(Skin.sans(13, .heavy))
                Spacer()
                if done { Text("Accepted").font(Skin.sans(9, .heavy)).textCase(.uppercase).foregroundColor(Skin.green) } else {
                    NavButton(label: quest.key == nil ? "Accept" : "Groom \(quest.key!)", enabled: ready && !needsProject) {
                        Task { await rounds.accept(quest, id: id, project: project) }
                    }
                }
            }
            if !quest.why.isEmpty { Text(quest.why).font(Skin.sans(11)).opacity(0.6) }
            ForEach(quest.objectives, id: \.self) { o in
                HStack(spacing: 6) { Image(systemName: "square").foregroundColor(Skin.amber); Text(o).font(Skin.sans(11)) }
            }
            if needsProject { Text(Skin.wording.pickProjectToAccept).font(Skin.sans(9)).foregroundColor(Skin.amber) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.amber.opacity(done ? 0.03 : 0.08)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Skin.amber.opacity(done ? 0.2 : 0.5))))
        .opacity(done ? 0.6 : 1)
    }
}

private struct AdventureCard: View {
    @Environment(RoundStore.self) private var rounds
    let adventure: Adventure
    let id: String
    let project: String
    let ready: Bool

    var body: some View {
        let done = rounds.accepted.contains(id)
        let needsProject = adventure.key == nil && project.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("🗺").font(Skin.sans(15))
                Text(Skin.wording.adventure).font(Skin.sans(9, .heavy)).textCase(.uppercase).foregroundColor(Skin.purple)
                if let k = adventure.key { Text(k).font(Skin.mono(10, .heavy)).foregroundColor(Skin.amber) }
                Text(adventure.title).font(Skin.sans(13, .heavy))
                Spacer()
                if done { Text("Accepted").font(Skin.sans(9, .heavy)).textCase(.uppercase).foregroundColor(Skin.green) } else {
                    NavButton(label: Skin.wording.acceptQuests(adventure.quests.count), enabled: ready && !needsProject && !adventure.quests.isEmpty) {
                        Task { await rounds.accept(adventure, id: id, project: project) }
                    }
                }
            }
            if !adventure.goal.isEmpty { Text(adventure.goal).font(Skin.sans(11)).opacity(0.6) }
            ForEach(Array(adventure.quests.enumerated()), id: \.offset) { i, q in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1)").font(Skin.sans(11, .black)).foregroundColor(Skin.purple).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(q.title).font(Skin.sans(12, .semibold))
                        Text(Skin.wording.oneRound(q.objectives.count)).font(Skin.sans(9)).opacity(0.5)
                    }
                    if i < adventure.quests.count - 1 { Spacer(); Text("→").opacity(0.4) }
                }
            }
            if needsProject { Text(Skin.wording.pickProjectToAccept).font(Skin.sans(9)).foregroundColor(Skin.amber) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.purple.opacity(done ? 0.03 : 0.1)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Skin.purple.opacity(done ? 0.2 : 0.6))))
        .opacity(done ? 0.6 : 1)
    }
}
