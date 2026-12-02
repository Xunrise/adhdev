import DashCore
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
    private(set) var clientSections: [String: [ListSection]] = [:]
    private(set) var entries: [String: Entry] = [:]
    /// Everything HOME, Day and History draw, computed once per board rev (and when the ended focus blocks change).
    private(set) var charts: ChartAggregates?
    private var blocks: [FocusBlock] = []
    private var accountColors: [String: Color] = [:]
    /// The latest completion, offered for undo for `Tuning.Feedback.undoToast` seconds.
    var undoOffer: UndoOffer?
    /// The round combo that pitches the completion chord; the fight store (later) raises it, 1 otherwise.
    var combo = 1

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
            if let b = try await api.board() {
                apply(b)
                // Focus minutes come from the block history; a missing route or a failure keeps the last blocks.
                if let fresh = try? await api.focusHistory(), fresh != blocks { blocks = fresh; charts = ChartAggregates(board: b, blocks: fresh) }
            }
            if errorIsPoll { error = nil; errorIsPoll = false }
        } catch { self.error = error.localizedDescription; errorIsPoll = true }
    }

    private func apply(_ b: Board) {
        if let last = lastLevel, b.stats.level > last { levelUps += 1; Sound.levelUp() }
        lastLevel = b.stats.level
        nowOpen = b.accounts.reduce(0) { $0 + $1.counts.open }
        nowOverdue = b.accounts.reduce(0) { $0 + $1.counts.overdue }
        nowSections = Lists.now(b)
        clientSections = Dictionary(uniqueKeysWithValues: b.accounts.map { ($0.name, Lists.client($0)) })
        entries = Dictionary(Lists.entries(b).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        accountColors = Dictionary(uniqueKeysWithValues: b.accounts.map { ($0.name, Neon.color($0)) })
        charts = ChartAggregates(board: b, blocks: blocks)
        board = b
    }

    func color(account: String) -> Color { accountColors[account] ?? Neon.fallback }

    /// A tool call whose failure shows in the top bar instead of throwing.
    func call<T: Decodable & Sendable>(_ name: String, _ args: some Encodable & Sendable = [String: String](), as: T.Type = T.self) async -> T? {
        do { return try await api.tool(name, args, as: T.self) } catch {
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
