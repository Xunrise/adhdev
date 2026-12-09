import ADHDevCore
import Observation
import SwiftUI

/// One boss's card from the fights list. Every boss has its own instance, assigned only when its data changed,
/// so a streaming boss redraws only the views that read it.
@MainActor @Observable
final class BossModel: Identifiable {
    nonisolated var id: String { key }
    let key: String
    fileprivate(set) var boss: Boss
    init(_ boss: Boss) { key = boss.key; self.boss = boss }
}

/// The full session view of one ticket, polled only while something watches it (the battle, a task view).
@MainActor @Observable
final class SessionModel {
    let key: String
    fileprivate(set) var view: SessionView?
    init(key: String) { self.key = key }
}

struct FightInfo: Equatable, Identifiable {
    let id: Int
    let keys: [String]
}

/// Open fights, polled every `Tuning.Poll.fights` seconds, plus the full views of the sessions being watched.
/// The list changes shape rarely (`fights`); everything that streams lives in per-boss models.
@MainActor @Observable
final class FightStore {
    private(set) var fights: [FightInfo] = []
    /// False until the first answer, so a screen does not mistake "not loaded" for "gone".
    private(set) var loaded = false
    /// The battle's target (one battle is on screen at a time).
    var target: String?
    /// The fight the battle screen shows, nil elsewhere. Sessions of its bosses are watched while it is set.
    private(set) var battleFight: Int?

    /// Mutated only when a boss or a watched session appears or goes (never per poll), so a reader of a look-up
    /// redraws on those and otherwise only on the model's own properties.
    private var bosses: [String: BossModel] = [:]
    private var sessions: [String: SessionModel] = [:]
    @ObservationIgnored private var watchers: [String: Int] = [:]
    /// Set by the battle: events of the watched sessions (attacks, warnings, tool calls).
    @ObservationIgnored var onEvents: ((String, [BossEvent]) -> Void)?
    @ObservationIgnored private var threads: [String: ThreadModel] = [:]

    private let board: BoardStore
    private var api: API { board.api }

    init(board: BoardStore) { self.board = board }

    func run() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(Tuning.Poll.fights))
        }
    }

    func refresh() async {
        if let list = try? await api.fights() { apply(list) }
        let keys = Array(watchers.keys)
        guard !keys.isEmpty else { return }
        let api = api
        let views = await withTaskGroup(of: SessionView?.self) { group in
            for k in keys { group.addTask { try? await api.session(k) } }
            return await group.reduce(into: [SessionView]()) { if let v = $1 { $0.append(v) } }
        }
        for v in views { apply(v) }
    }

    // MARK: reading

    func boss(_ key: String) -> BossModel? { bosses[key] }
    func session(_ key: String) -> SessionModel? { sessions[key] }
    func fight(id: Int) -> FightInfo? { fights.first { $0.id == id } }
    func fight(of key: String) -> FightInfo? { fights.first { $0.keys.contains(key) } }

    /// Starts polling the full view of `key` until `unwatch`.
    func watch(_ key: String) {
        watchers[key, default: 0] += 1
        if sessions[key] == nil { sessions[key] = SessionModel(key: key) }
        if watchers[key] == 1 { Task { if let v = try? await api.session(key) { apply(v) } } }
    }

    func unwatch(_ key: String) {
        guard let n = watchers[key] else { return }
        if n > 1 { watchers[key] = n - 1; return }
        watchers[key] = nil
        sessions[key] = nil
    }

    /// The battle screen appears/disappears: its bosses' sessions are watched while it is on screen.
    func enterBattle(_ id: Int) { battleFight = id }
    func leaveBattle() { battleFight = nil }

    // MARK: thread

    /// The Reader's model of `key`'s conversation; created on first ask, filled by `loadThread`.
    func thread(_ key: String) -> ThreadModel {
        if let t = threads[key] { return t }
        let t = ThreadModel(key: key)
        t.setLive(sessions[key]?.view)
        threads[key] = t
        return t
    }

    /// (Re)loads the newest page. Called on a new target, after an attack and when a session ends: no polling.
    func loadThread(_ key: String) async {
        let t = thread(key)
        guard t.begin() else { return }
        defer { t.end() }
        if let page = try? await api.thread(key, limit: Tuning.Reader.pageSize) { t.merge(page, older: false) }
        // The route changes with the turns, not with every poll.
        if let last = t.turns.last?.id, last != t.routedAt, let r = try? await api.route(key) {
            t.routedAt = last
            t.setCards(ChangeCard.cards(from: r))
            t.setRoute(r)
            await loadNotes(key)
        }
    }

    func loadNotes(_ key: String) async {
        if let n = try? await api.notes(key) { thread(key).setNotes(n) }
    }

    /// Runs a `note.*` tool, then refetches the session's notes. Returns the note the tool answered with.
    @discardableResult
    func note(_ key: String, _ name: String, _ args: NoteArgs) async -> Note? {
        let n = await board.call(name, args, as: Note.self)
        await loadNotes(key)
        return n
    }

    /// Loads older pages until `turn` is there; stops when there are no more or a page adds nothing.
    func load(_ key: String, through turn: Int) async {
        let t = thread(key)
        while t.more, let first = t.turns.first?.id, first > turn {
            await loadOlder(key)
            if t.turns.first?.id == first { break }
        }
    }

    /// The page before the oldest loaded turn.
    func loadOlder(_ key: String) async {
        let t = thread(key)
        guard t.more, let before = t.turns.first?.id, t.begin() else { return }
        defer { t.end() }
        if let page = try? await api.thread(key, before: before, limit: Tuning.Reader.pageSize) { t.merge(page, older: true) }
    }

    // MARK: polling

    private func apply(_ list: [Fight]) {
        for f in list { for b in f.bosses {
            if let m = bosses[b.key] { if m.boss != b { m.boss = b } } else { bosses[b.key] = BossModel(b) }
        } }
        let infos = list.map { FightInfo(id: $0.id, keys: $0.bosses.map(\.key)) }
        let alive = Set(infos.flatMap(\.keys))
        for k in bosses.keys where !alive.contains(k) { bosses[k] = nil }
        if infos != fights { fights = infos }
        loaded = true
        if let t = target, !alive.contains(t) { target = nil }
    }

    private func apply(_ v: SessionView) {
        guard let m = sessions[v.key] else { return }
        var reload = false
        if let old = m.view, old != v {
            let events = BossEvents.between(old, v)
            if !events.isEmpty { onEvents?(v.key, events) }
            reload = events.contains { if case .attack = $0 { true } else { false } } || (old.state != .ended && v.state == .ended)
        }
        if m.view != v { m.view = v }
        if let t = threads[v.key] {
            t.setLive(v)
            if reload { Task { await loadThread(v.key) } }
        }
    }

    // MARK: battle target

    /// Moves the target `by` places through the visible fight (Tab, swipe).
    func cycleTarget(by step: Int) {
        guard let id = battleFight, let keys = fight(id: id)?.keys, keys.count > 1 else { return }
        let i = target.flatMap { keys.firstIndex(of: $0) } ?? 0
        select(keys[((i + step) % keys.count + keys.count) % keys.count])
    }

    func select(_ key: String) {
        guard key != target else { return }
        target = key
        Sound.hover(); Sound.click()
    }

    // MARK: actions

    private struct Join: Encodable { let key: String; let fight: Int?; let agent: Bool; let focus: [String]? }
    private struct Flee: Encodable { let key: String; let status: String }
    private struct Defeat: Encodable { let key: String; let summary: String? }
    private struct Prompt: Encodable { let text: String; let shown: String? }
    private struct Option: Encodable { let optionId: String }
    private struct Start: Encodable { let prompt: String?; var shown: String? = nil }
    private struct Joined: Decodable, Sendable { let fight: Int }
    private struct Done: Decodable, Sendable {}

    /// Puts the ticket in a fight (a new one, or `fight`). `focus` is what the first turn should go after (appended to
    /// the seed). Returns the fight id.
    @discardableResult
    func join(_ key: String, fight: Int? = nil, agent: Bool = true, focus: [String] = []) async -> Int? {
        let r = await board.call("fight.join", Join(key: key, fight: fight, agent: agent, focus: focus.isEmpty ? nil : focus), as: Joined.self)
        await settle()
        if r != nil { Sound.start() }
        return r?.fight
    }

    private struct TaskStart: Encodable { let prompt: String; let project: String? }
    private struct Started: Decodable, Sendable { let key: String; let fight: Int }

    /// `task.start`: the daemon files a ticket for `prompt` (naming it, and picking a project when none is given) and
    /// puts it in a new fight. Returns the fight id.
    func startTask(prompt: String, project: String?) async -> Int? {
        let r = await board.call("task.start", TaskStart(prompt: prompt, project: project), as: Started.self)
        await settle()
        if r != nil { Sound.start() }
        return r?.fight
    }

    private struct Branch: Encodable { let key: String; let turn: Int }

    /// `session.branch`: a child session that starts from `key`'s turns up to `turn`, in a new fight. Returns its key;
    /// the parent's route is reloaded to show it.
    func branch(_ key: String, turn: Int) async -> String? {
        let r = await board.call("session.branch", Branch(key: key, turn: turn), as: Started.self)
        await settle()
        thread(key).routedAt = nil
        await loadThread(key)
        if r != nil { Sound.start() }
        return r?.key
    }

    /// Where the ticket goes (canceled, todo, backlog); its session stops.
    func flee(_ key: String, to status: String) async {
        _ = await board.call("fight.flee", Flee(key: key, status: status), as: Done.self)
        await settle()
    }

    func defeat(_ key: String, summary: String? = nil) async -> Bool {
        let ok = await board.call("fight.defeat", Defeat(key: key, summary: summary), as: Done.self) != nil
        await settle()
        return ok
    }

    /// `shown`: what the chat shows when `text` carries a briefing the user didn't type.
    func prompt(_ key: String, _ text: String, shown: String? = nil) async { await send(key, "prompt", Prompt(text: text, shown: shown)) }
    func answer(_ key: String, _ optionId: String) async { await send(key, "permission", Option(optionId: optionId)) }
    func cancel(_ key: String) async { await send(key, "cancel") }
    /// Starts (or resumes) the session; with a prompt it replaces the ticket seed.
    func start(_ key: String, prompt: String? = nil, shown: String? = nil) async { await send(key, "start", Start(prompt: prompt, shown: shown)) }

    private func send(_ key: String, _ action: String, _ args: some Encodable & Sendable = [String: String]()) async {
        do {
            let v = try await api.acp(key, action, args)
            apply(v)
        } catch { board.report("\(action) \(key): \(error.localizedDescription)") }
        await refresh()
    }

    private func settle() async {
        await board.refresh()
        await refresh()
    }
}

/// Polls the full session views of `keys` while the view is on screen.
extension View {
    func watchSessions(_ keys: [String]) -> some View { modifier(WatchSessions(keys: keys)) }
}

private struct WatchSessions: ViewModifier {
    @Environment(FightStore.self) private var fights
    let keys: [String]

    func body(content: Content) -> some View {
        content.task(id: keys) {
            keys.forEach(fights.watch)
            // Parked until the view goes away or the keys change.
            try? await Task.sleep(for: .seconds(86_400))
            keys.forEach(fights.unwatch)
        }
    }
}
