import ADHDevCore
import Observation
import SwiftUI

/// The board, polled every `Tuning.Poll.board` seconds. Unchanged boards (same `rev`) never reach the views.
/// Stores are split by update rate so a fast one never redraws views that only need a slow one:
/// `BoardStore` (2 s), `Clock` (1 s, timer views only). Mutations go through `api.tool(...)` followed by `refresh()`.
@MainActor @Observable
final class BoardStore {
    private(set) var board: Board?
    private(set) var error: String?
    /// Bumped on every level-up; the banner keys on it.
    private(set) var levelUps = 0
    /// Sidebar totals, computed once per board.
    private(set) var nowOpen = 0
    private(set) var nowOverdue = 0
    /// List sections, computed once per board `rev` (never in a view body).
    private(set) var nowSections: [ListSection] = []
    private(set) var entries: [String: Entry] = [:]
    /// The sidebar's Recent section: opened here or touched by Claude or the CLI, newest first.
    private(set) var recent: [Entry] = []
    private var openedAt: [String: Date] = BoardStore.loadOpened()
    private var activity: [RecentTicket] = []
    /// Everything HOME, Day and History draw, computed once per board rev (and when the ended focus blocks change).
    private(set) var charts: ChartAggregates?
    private var blocks: [FocusBlock] = []
    /// The pomodoro and the round, read from every poll (the board's `rev` does not cover them).
    private(set) var focus: FocusLive?
    private(set) var round: RoundLive?
    /// Everything the FOCUS page draws, computed when the ended blocks or the board change.
    private(set) var focusStats: FocusStats?
    /// The break the daemon offers after a completed block (5, or 15 after every 4th), until started or skipped.
    private(set) var breakOffer: Int?
    private var dismissedBreak: Int?
    /// The length the next block starts with (presets and +/-5 before starting).
    var focusLength = FocusTimer.clamp(Prefs.int(Prefs.Key.focusLength))
    private var accountHex: [String: String] = [:]
    private var accountTitles: [String: String] = [:]
    /// The latest completion, offered for undo for the undo-toast setting's seconds.
    var undoOffer: UndoOffer?
    /// The round's tier step (1...4) that pitches the completion chord; 1 outside a round.
    private(set) var combo = 1

    /// Set by the round store: the round that was running when a poll finds none (finished by the daemon's timer,
    /// abandoned or superseded).
    @ObservationIgnored var onRoundEnd: ((RoundLive) -> Void)?

    let api: API
    private var lastLevel: Int?
    private var errorIsPoll = false

    init(api: API = API()) { self.api = api }

    /// Polls until cancelled.
    func run() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(Tuning.Poll.board))
        }
    }

    func refresh() async {
        do {
            let p = try await api.poll()
            let blocksMoved = applyLive(p.live)
            if let b = p.board { apply(b) }
            // A daemon without `ticket.recent` (older build) leaves only the tasks opened here.
            let fresh = (try? await api.recentTickets()) ?? activity
            if p.board != nil || fresh != activity { activity = fresh; updateRecent() }
            // Focus minutes come from the block history. It is refetched when the board changes or a block starts or
            // ends (an abandoned block earns no XP, so the rev alone would miss it). A missing route or a failure
            // keeps the last blocks.
            if p.board != nil || blocksMoved, let fresh = try? await api.focusHistory() {
                let changed = fresh != blocks
                blocks = fresh
                if let b = board, changed || p.board != nil {
                    if changed { charts = ChartAggregates(board: b, blocks: fresh) }
                    focusStats = FocusStats(blocks: fresh, today: b.today) { [entries] in entries[$0]?.account }
                }
            }
            if errorIsPoll { error = nil; errorIsPoll = false }
        } catch { self.error = error.localizedDescription; errorIsPoll = true }
    }

    /// Takes the live fields. Only assigns what changed, so views that read `focus` redraw when a block starts or
    /// ends and not on every poll. Returns whether the running or last block is a different one.
    private func applyLive(_ l: Live) -> Bool {
        let f = l.focus
        let moved = f?.active?.id != focus?.active?.id || f?.last?.id != focus?.last?.id
        // A block that ran out (or was ended here) chimes once, when the daemon reports it completed.
        if let was = focus?.active, f?.active == nil, let last = f?.last, last.id == was.id, last.outcome == "completed" {
            Sound.focusDone(); Haptics.thud()
        }
        if f != focus { focus = f }
        if let was = round, l.round == nil { onRoundEnd?(was) }
        if l.round != round { round = l.round }
        let step = Combo.step(tier: l.round?.tier)
        if step != combo { combo = step }
        let offer = FocusTimer.breakOffer(f, dismissed: dismissedBreak, now: Date())
        if offer != breakOffer { breakOffer = offer }
        return moved
    }

    private func apply(_ b: Board) {
        if let last = lastLevel, b.stats.level > last { levelUps += 1; Sound.levelUp() }
        lastLevel = b.stats.level
        nowOpen = b.accounts.reduce(0) { $0 + $1.counts.open }
        nowOverdue = b.accounts.reduce(0) { $0 + $1.counts.overdue }
        nowSections = Lists.now(b)
        entries = Dictionary(Lists.entries(b).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        accountTitles = Dictionary(uniqueKeysWithValues: b.accounts.map { ($0.name, $0.title) })
        accountHex = Dictionary(uniqueKeysWithValues: b.accounts.compactMap { a in a.color.map { (a.name, $0) } })
        charts = ChartAggregates(board: b, blocks: blocks)
        board = b
    }

    /// Remembers a task opened in the app (the newest `openedLimit`, across launches).
    func opened(_ ref: String) {
        openedAt[ref] = Date()
        if openedAt.count > Tuning.Feedback.openedLimit {
            openedAt = Dictionary(uniqueKeysWithValues: openedAt.sorted { $0.value > $1.value }.prefix(Tuning.Feedback.openedLimit).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(openedAt.mapValues(\.timeIntervalSince1970), forKey: Prefs.Key.opened)
        updateRecent()
    }

    private static func loadOpened() -> [String: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: Prefs.Key.opened) as? [String: Double] ?? [:]
        return raw.mapValues(Date.init(timeIntervalSince1970:))
    }

    private func updateRecent() {
        let r = Lists.recent(entries: entries, opened: openedAt, activity: activity)
        if r != recent { recent = r }
    }

    func skipBreak() {
        dismissedBreak = focus?.last?.id
        breakOffer = nil
    }

    /// What the UI calls an account: its display name, else the name the ingest gave it.
    func title(account: String) -> String { accountTitles[account] ?? account }

    /// The board's `#rrggbb` for an account; the skin turns it into a colour.
    func hex(account: String) -> String? { accountHex[account] }

    /// Shows a failure in the top bar (until the next own call or poll success clears it).
    func report(_ message: String) { error = message; errorIsPoll = false }

    /// A tool call whose failure shows in the top bar instead of throwing.
    func call<T: Decodable & Sendable>(_ name: String, _ args: some Encodable & Sendable = [String: String](), as: T.Type = T.self) async -> T? {
        do { return try await api.tool(name, args, as: T.self) } catch {
            // A view that went away cancels its own load; that is not a failure.
            if Task.isCancelled { return nil }
            self.error = "\(name): \(error.localizedDescription)"; errorIsPoll = false
            return nil
        }
    }
}

struct UndoOffer: Equatable, Identifiable {
    let id = UUID()
    let ref: String
    let title: String
}

/// A 1 s tick for views that show a running time. Nothing else reads it.
@MainActor @Observable
final class Clock {
    private(set) var now = Date()

    func run() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Tuning.Poll.clock))
            now = Date()
        }
    }
}
