import DashCore
import SwiftUI

/// Prep the next round: pick bosses, invent goals, ask the quest giver, set the length and see what it is worth.
/// During a break the banner counts the break down. Active prep time (this screen visible, app active, input in
/// the last 20 s) is reported by the `RoundStore`.
struct PrepScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    @AppStorage("prepProject") private var project = ""

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    BreakBanner()
                    RoundPanel()
                    Panel("PICK BOSSES") { BossPicker(project: project) }
                }
                .frame(width: 440)
                VStack(alignment: .leading, spacing: 14) {
                    LineupPanel(project: $project)
                    QuestGiverPanel(project: project)
                }
            }
            .padding(20)
        }
        .task { await rounds.reportPrep(readOnly: true) }
        .onDisappear { Task { await rounds.reportPrep() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("⚔ PREP THE ROUND").font(skin.font(.numeral, 20, .black))
                Spacer()
                Text("PREP XP +\(rounds.prepPending)").font(skin.font(.label, 12, .black)).foregroundColor(skin.ink.xp)
                    .contentTransition(.numericText()).animation(.spring, value: rounds.prepPending)
            }
            Text("\(rounds.prepMinutes)m prepping · counts while you use this screen").font(skin.font(.label, 10)).opacity(0.6)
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
                Text("BREAK · prep the next round while you rest").font(skin.font(.label, 11, .heavy))
                Spacer()
                BreakCountdown(block: b)
            }
            .padding(10).background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.rest.opacity(0.1)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.rest.opacity(0.5))))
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

// MARK: - Picker

/// Any open task, grouped by client and project, searchable. A Secretary item is mirrored into the chosen project
/// when picked.
private struct BossPicker: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    let project: String
    @State private var q = ""

    var body: some View {
        let groups = self.groups()
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search open tasks…", text: $q).textFieldStyle(.plain)
                .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
            if project.isEmpty {
                Text("Pick a project (right) to pick external items: they are mirrored into it.").font(skin.font(.label, 10)).foregroundColor(skin.ink.warn)
            }
            if groups.isEmpty { Text("NOTHING TO PICK").font(skin.font(.label, 11, .heavy)).opacity(0.35).padding(.vertical, 20) }
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(groups, id: \.title) { g in
                    Text(g.title).font(skin.font(.label, 10, .heavy)).foregroundColor(g.color).padding(.top, 8)
                    ForEach(g.entries) { row($0, color: g.color) }
                }
            }
        }
    }

    private struct Group { let title: String; let color: Color; let entries: [Entry] }

    private func groups() -> [Group] {
        let needle = q.trimmingCharacters(in: .whitespaces)
        var out: [Group] = []
        for a in store.board?.accounts ?? [] {
            for p in a.projects {
                let es = p.items.filter { !$0.isDone && !rounds.has(key: $0.ticket ?? "") && (needle.isEmpty || matches($0, needle, p.name, a.name)) }
                    .compactMap { store.entries[$0.ref] }
                if !es.isEmpty { out.append(Group(title: "\(a.name) · \(p.name)", color: skin.account(store.hex(account: a.name)), entries: es)) }
            }
        }
        return out
    }

    private func matches(_ i: Item, _ q: String, _ project: String, _ account: String) -> Bool {
        [i.title, i.ref, project, account].contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private func row(_ e: Entry, color: Color) -> some View {
        let external = e.item.ticket == nil
        let blocked = external && project.isEmpty
        return JuicyButton(color: color, lift: 1.015, radius: 8, action: { Task { await rounds.pick(e, project: project) } }) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: skin.r(2)).fill(color).frame(width: 3, height: 22)
                Text(e.item.title).font(skin.font(.body, 12)).lineLimit(1)
                Spacer()
                if external { Text("mirror").font(skin.font(.label, 9)).opacity(0.5) }
                else if let t = e.item.ticket { Text(t).font(skin.font(.label, 9, .heavy)).foregroundColor(skin.ink.heat) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .opacity(blocked ? 0.35 : 1).allowsHitTesting(!blocked)
    }
}

// MARK: - Lineup

private struct LineupPanel: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    @Binding var project: String
    @State private var invent = ""
    @State private var pickingProject = false

    var body: some View {
        let n = rounds.lineup.count
        Panel("LINEUP · \(n) BOSS\(n == 1 ? "" : "ES")") {
            if rounds.lineup.isEmpty {
                Text("Pick bosses on the left, invent one below, or ask the quest giver.").font(skin.font(.body, 11)).opacity(0.5)
            }
            ForEach(rounds.lineup) { slot($0) }
            HStack(spacing: 6) {
                TextField("Invent a goal on the spot…", text: $invent).textFieldStyle(.plain).onSubmit(add)
                    .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
                NavButton(label: project.isEmpty ? "PROJECT…" : "◆ \(project)") { pickingProject = true }
                    .popover(isPresented: $pickingProject) { ProjectPicker(project: $project).padding(12).frame(width: 320) }
                NavButton(label: "+ ADD", enabled: !invent.isEmpty && !project.isEmpty, action: add)
            }
        }
    }

    private func add() {
        let t = invent
        guard !t.isEmpty, !project.isEmpty else { return }
        invent = ""
        Task { await rounds.invent(t, project: project) }
    }

    private func slot(_ s: RoundStore.Slot) -> some View {
        HStack(spacing: 10) {
            MiniCrab(state: s.agent ? .turn : .ended).frame(width: 32, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s.key).font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.heat)
                    if s.objectives { Text("OBJECTIVES ×1.25").font(skin.font(.label, 8, .heavy)).foregroundColor(skin.ink.good) }
                }
                Text(s.title).font(skin.font(.body, 12, .semibold)).lineLimit(1)
            }
            Spacer()
            Chip(label: s.agent ? "🤖 CLAUDE" : "✋ SOLO", on: s.agent, color: s.agent ? skin.ink.boss : skin.ink.primary) { rounds.toggleAgent(s.key) }
            Chip(label: "✕", on: false, color: skin.ink.danger) { rounds.remove(s.key) }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(0.04)))
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }
}

// MARK: - Round length, preview, start

private struct RoundPanel: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(RoundStore.self) private var rounds
    @AppStorage(Prefs.Key.presets) private var presets = Prefs.defaultPresets

    var body: some View {
        let minutes = store.focusLength
        let est = RewardPreview.estimate(rounds.lineup.map { .init(solo: !$0.agent, objectives: $0.objectives) }, minutes: minutes, prep: rounds.prepPending)
        let claude = rounds.lineup.filter(\.agent).count, solo = rounds.lineup.count - claude
        Panel("ROUND") {
            HStack(spacing: 6) {
                ForEach(Prefs.presets(presets), id: \.self) { m in Chip(label: "\(m) MIN", on: minutes == m, color: skin.ink.good) { store.focusLength = m } }
                Chip(label: "−5", on: false, color: skin.ink.good) { store.focusLength = FocusTimer.clamp(minutes - Tuning.Focus.step) }
                Chip(label: "+5", on: false, color: skin.ink.good) { store.focusLength = FocusTimer.clamp(minutes + Tuning.Focus.step) }
                Text("\(minutes) min").font(skin.font(.label, 11, .heavy)).opacity(0.6).padding(.leading, 6)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("PREVIEW · an estimate, the daemon scores the round").font(skin.font(.label, 9, .heavy)).opacity(0.45)
                Text("base \(Int(est.base)) + bounties \(Int(est.bounties)) (\(claude)×40 + \(solo)×25, ×1.25 with objectives)").font(skin.font(.label, 11))
                Text("× combo ×1–×3 · × sweep ×\(String(format: "%.2f", est.sweep)) if every boss falls · + prep \(Int(est.prep))")
                    .font(skin.font(.label, 11)).opacity(0.7)
                Text("every boss falls: \(est.total(tier: 1)) XP at ×1 · \(est.total(tier: 3)) XP at ×3")
                    .font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.xp)
            }
            HStack {
                if store.round != nil { Text("A round is running. Finish it first.").font(skin.font(.label, 10)).foregroundColor(skin.ink.warn) }
                Spacer()
                NavButton(label: "⚔ START ROUND", enabled: !rounds.lineup.isEmpty && store.round == nil && !rounds.starting) {
                    Task { await rounds.startRound(minutes: minutes) }
                }
            }
        }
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

    var body: some View {
        let key = QuestGiver.key(project: project)
        VStack(alignment: .leading, spacing: 10) {
            ClaudePanel(key: key, title: "QUEST GIVER · \(project.isEmpty ? "home" : project)", fightButtons: false) { text in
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
    @Environment(\.skin) private var skin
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
                Text("📜").font(skin.font(.body, 14))
                if let k = quest.key { Text(k).font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.heat) }
                Text(quest.title).font(skin.font(.body, 13, .heavy))
                Spacer()
                if done { Text("ACCEPTED").font(skin.font(.label, 9, .heavy)).foregroundColor(skin.ink.good) } else {
                    NavButton(label: quest.key == nil ? "ACCEPT" : "GROOM \(quest.key!)", enabled: ready && !needsProject) {
                        Task { await rounds.accept(quest, id: id, project: project) }
                    }
                }
            }
            if !quest.why.isEmpty { Text(quest.why).font(skin.font(.body, 11)).opacity(0.6) }
            ForEach(quest.objectives, id: \.self) { o in
                HStack(spacing: 6) { Image(systemName: "square").foregroundColor(skin.ink.boss); Text(o).font(skin.font(.body, 11)) }
            }
            if needsProject { Text("Pick a project (lineup panel) to accept.").font(skin.font(.label, 9)).foregroundColor(skin.ink.warn) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.boss.opacity(done ? 0.03 : 0.08)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.boss.opacity(done ? 0.2 : 0.5))))
        .opacity(done ? 0.6 : 1)
    }
}

private struct AdventureCard: View {
    @Environment(\.skin) private var skin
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
                Text("🗺").font(skin.font(.body, 15))
                Text("ADVENTURE").font(skin.font(.label, 9, .heavy)).foregroundColor(skin.ink.xp)
                if let k = adventure.key { Text(k).font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.heat) }
                Text(adventure.title).font(skin.font(.body, 13, .heavy))
                Spacer()
                if done { Text("ACCEPTED").font(skin.font(.label, 9, .heavy)).foregroundColor(skin.ink.good) } else {
                    NavButton(label: "ACCEPT · \(adventure.quests.count) QUESTS", enabled: ready && !needsProject && !adventure.quests.isEmpty) {
                        Task { await rounds.accept(adventure, id: id, project: project) }
                    }
                }
            }
            if !adventure.goal.isEmpty { Text(adventure.goal).font(skin.font(.body, 11)).opacity(0.6) }
            ForEach(Array(adventure.quests.enumerated()), id: \.offset) { i, q in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1)").font(skin.font(.label, 11, .black)).foregroundColor(skin.ink.xp).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(q.title).font(skin.font(.body, 12, .semibold))
                        Text("\(q.objectives.count) subtasks · one round").font(skin.font(.label, 9)).opacity(0.5)
                    }
                    if i < adventure.quests.count - 1 { Spacer(); Text("→").opacity(0.4) }
                }
            }
            if needsProject { Text("Pick a project (lineup panel) to accept.").font(skin.font(.label, 9)).foregroundColor(skin.ink.warn) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.xp.opacity(done ? 0.03 : 0.1)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.xp.opacity(done ? 0.2 : 0.6))))
        .opacity(done ? 0.6 : 1)
    }
}
