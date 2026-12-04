import AppKit
import ADHDevCore
import Observation
import SwiftUI

/// Everything about the next and the running round that the daemon does not own: the lineup being prepared,
/// prep time, the reading credit, the quest giver's accepted offers and the summary card. The daemon scores the
/// round; this store only reports what the app alone can know (prep minutes, real reading) and starts and
/// presents rounds.
@MainActor @Observable
final class RoundStore {
    struct Slot: Identifiable, Equatable {
        let key: String
        var title: String
        var agent: Bool
        /// The ticket came with objectives: its bounty pays x1.25.
        var objectives: Bool
        /// Objectives ticked in Quick Look: they go to Claude's first turn (not scored).
        var focus: [String] = []
        var id: String { key }
    }

    private(set) var lineup: [Slot] = []
    /// The summary of the round that just ended, until dismissed.
    var summary: RoundRecord?
    /// Prep XP banked for the next round (from the daemon's answers).
    private(set) var prepPending = 0
    /// Whole prep minutes so far; changes once a minute, so a view may read it.
    private(set) var prepMinutes = 0
    private(set) var starting = false
    /// Quest and adventure offers already accepted (by `Offer.id`).
    private(set) var accepted: Set<String> = []

    @ObservationIgnored private var words = WordTracker()
    @ObservationIgnored private var reading = ReadBudget()
    @ObservationIgnored private var prep = PrepClock()
    @ObservationIgnored private var roundID: Int?

    private let board: BoardStore
    private let fights: FightStore
    private let nav: Navigator

    init(board: BoardStore, fights: FightStore, nav: Navigator) {
        self.board = board; self.fights = fights; self.nav = nav
        board.onRoundEnd = { [weak self] r in self?.roundEnded(r) }
    }

    // MARK: 1 s loop: reading credit and prep time

    func run() async {
        InputActivity.install()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Tuning.Poll.clock))
            tick()
        }
    }

    private func tick() {
        let active = NSApp.isActive, input = InputActivity.last
        if let r = board.round {
            if r.id != roundID { roundID = r.id; words.reset(); reading.reset() }
            for b in r.lineup {
                let segments = fights.boss(b.key)?.boss.session.segments ?? []
                reading.add(words: words.observe(b.key, segments: segments))
            }
            var inBattle = false
            if case .battle = nav.screen { inBattle = true }
            if let s = reading.tick(visible: inBattle, active: active, lastInput: input) { Task { await postRead(s) } }
        } else if roundID != nil {
            roundID = nil; words.reset(); reading.reset()
        }
        prep.tick(visible: nav.screen == .prep, active: active, lastInput: input)
        if prep.minutes != prepMinutes { prepMinutes = prep.minutes }
    }

    private struct Seconds: Encodable { let seconds: Double }
    private struct Credited: Decodable, Sendable { let credited: Bool }

    /// Quiet on failure: a lost batch of reading credit is not worth a message.
    private func postRead(_ seconds: Double) async {
        _ = try? await board.api.tool("round.read", Seconds(seconds: seconds), as: Credited.self)
    }

    // MARK: prep: lineup

    func has(key: String) -> Bool { lineup.contains { $0.key == key } }

    func add(_ key: String, title: String, agent: Bool = true, objectives: Bool = false, focus: [String] = []) {
        guard !has(key: key) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) {
            lineup.append(Slot(key: key, title: title, agent: agent, objectives: objectives, focus: focus))
        }
        Sound.relief(); Haptics.align()
        if !objectives {
            // A ticket that already carries a checklist came with objectives.
            Task { if let t = await board.ticket(key), Checklist.has(t.body) { set(key) { $0.objectives = true } } }
        }
    }

    func remove(_ key: String) { withAnimation { lineup.removeAll { $0.key == key } } }
    func toggleAgent(_ key: String) { set(key) { $0.agent.toggle() } }
    func toggleObjectives(_ key: String) { set(key) { $0.objectives.toggle() } }
    func setFocus(_ key: String, _ focus: [String]) { set(key) { $0.focus = focus } }

    /// Drag reorder: `key` goes in front of `target`, or to the end.
    func move(_ key: String, before target: String?) {
        let order = PrepPick.reordered(lineup.map(\.key), moving: key, before: target)
        guard order != lineup.map(\.key) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { lineup = order.compactMap { k in lineup.first { $0.key == k } } }
    }

    private func set(_ key: String, _ change: (inout Slot) -> Void) {
        if let i = lineup.firstIndex(where: { $0.key == key }) { change(&lineup[i]) }
    }

    /// A board item as a boss: an ADHDev or linked ticket directly, an external item after mirroring it into
    /// `project`.
    func pick(_ e: Entry, project: String, focus: [String] = []) async {
        guard !e.item.isDone else { return }
        if let key = e.item.ticket {
            add(key, title: e.item.title, focus: focus)
        } else if !project.isEmpty, let key = await board.mirror(e.item.ref, project: project) {
            add(key, title: e.item.title, focus: focus)
        }
    }

    /// Invents a goal on the spot: an ADHDev ticket in `project`.
    func invent(_ title: String, project: String) async {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !project.isEmpty, let key = await board.create(project: project, title: t, body: "") else { return }
        add(key, title: t)
    }

    /// Bosses to pre-fill after a round: the undefeated ones.
    private func prefill(_ r: RoundRecord) {
        for b in r.carry {
            if !has(key: b.key) { lineup.append(Slot(key: b.key, title: title(of: b.key) ?? b.key, agent: !b.solo, objectives: b.objectives)) }
        }
    }

    /// The board's title of a ticket (own or mirrored), when it is on the board.
    private func title(of key: String) -> String? { item(of: key)?.title }

    /// The board item of a ticket (own or mirrored): its phase and gate state ride on it.
    func item(of key: String) -> Item? {
        (board.entries["adhd:\(key)"] ?? board.entries.values.first { $0.item.ticket == key })?.item
    }

    // MARK: prep: time and XP

    private struct PrepArgs: Encodable { var minutes: Double?; var subtasks: Int?; var groomed: Int?; var chained: Int? }
    private struct Banked: Decodable, Sendable { let xp: Int; let pending: Int }

    /// Reports the prep minutes not yet reported (the daemon caps them at 10 per call, so only the increments of a
    /// total that stays within the cap are sent). With nothing to report it just reads the pending prep XP.
    func reportPrep(readOnly: Bool = false) async {
        let due = readOnly ? nil : prep.due()
        guard let r = await board.call("round.prep", PrepArgs(minutes: due.map(Double.init)), as: Banked.self) else { return }
        prepPending = r.pending
    }

    // MARK: start

    private struct JoinArgs: Encodable { let key: String; let fight: Int?; let agent: Bool }
    private struct LineupEntry: Encodable { let key: String; let solo: Bool; let objectives: Bool }
    private struct StartArgs: Encodable {
        let plannedMin: Int; let lineup: [LineupEntry]; let fight: Int
        enum CodingKeys: String, CodingKey { case plannedMin = "planned_min", lineup, fight }
    }
    private struct Joined: Decodable, Sendable { let fight: Int }

    /// Puts the lineup in one fight, starts the round (which starts the focus block) and enters the battle.
    /// Claude bosses join after the round has started, so the daemon sees every `wait` of their first turn.
    func startRound(minutes: Int) async {
        guard !lineup.isEmpty, board.round == nil, !starting else { return }
        starting = true
        defer { starting = false }
        await reportPrep()
        let slots = lineup
        var fight: Int?
        for s in slots {
            guard let r = await board.call("fight.join", JoinArgs(key: s.key, fight: fight, agent: false), as: Joined.self) else { return }
            fight = r.fight
        }
        guard let fight else { return }
        let entries = slots.map { LineupEntry(key: $0.key, solo: !$0.agent, objectives: $0.objectives) }
        guard await board.call("round.start", StartArgs(plannedMin: minutes, lineup: entries, fight: fight), as: RoundLive.self) != nil else { return }
        prep.reset(); prepMinutes = 0; prepPending = 0
        withAnimation { lineup = [] }
        Sound.start(); Haptics.thud()
        await board.refresh()
        for s in slots where s.agent { await fights.join(s.key, fight: fight, agent: true, focus: s.focus) }
        nav.go(.battle(fight))
    }

    // MARK: quest giver

    private struct QuestStart: Encodable { let project: String?; let minutes: Int }
    private struct QuestAccept: Encodable { let offer: Quest; let project: String? }
    private struct AdventureAccept: Encodable { let offer: Adventure; let project: String? }
    private struct QuestAccepted: Decodable, Sendable { let key: String; let prep: Banked }
    private struct AdventureAccepted: Decodable, Sendable { let first: String?; let prep: Banked }

    /// Starts (or reuses) the quest giver of `project` and sends the first message.
    func askQuestGiver(_ text: String, project: String, minutes: Int) async {
        let key = QuestGiver.key(project: project)
        guard let v = await board.call("quest.start", QuestStart(project: project.isEmpty ? nil : project, minutes: minutes), as: SessionView.self) else { return }
        await fights.prompt(v.key.isEmpty ? key : v.key, text)
    }

    func accept(_ q: Quest, id: String, project: String) async {
        guard let r = await board.call("quest.accept", QuestAccept(offer: q, project: project.isEmpty ? nil : project), as: QuestAccepted.self) else { return }
        prepPending = r.prep.pending
        accepted.insert(id)
        add(r.key, title: title(of: r.key) ?? q.title, objectives: true)
        Sound.relief(); Haptics.thud()
        await board.refresh()
    }

    func accept(_ a: Adventure, id: String, project: String) async {
        guard let r = await board.call("adventure.accept", AdventureAccept(offer: a, project: project.isEmpty ? nil : project), as: AdventureAccepted.self) else { return }
        prepPending = r.prep.pending
        accepted.insert(id)
        if let first = r.first { add(first, title: a.quests.first?.title ?? first, objectives: true) }
        Sound.levelUp(); Haptics.thud()
        await board.refresh()
    }

    // MARK: round end

    /// The daemon finished the round (timer) or it was abandoned: fetch its record for the summary card and
    /// pre-fill the next prep with the bosses that did not fall.
    private func roundEnded(_ was: RoundLive) {
        Task {
            guard let r = try? await board.api.rounds(limit: 3).first(where: { $0.id == was.id }) else { return }
            prefill(r)
            summary = r
        }
    }

    /// "Break & prep": starts the offered break and opens prep (whose banner counts the break down).
    func breakAndPrep(breakMin: Int?) async {
        summary = nil
        if let m = breakMin { await board.startBreak(m) }
        nav.go(.prep)
    }
}
