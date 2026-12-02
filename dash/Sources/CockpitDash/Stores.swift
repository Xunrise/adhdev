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

    let api: API
    private var lastLevel: Int?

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
            if let b = try await api.board() { apply(b) }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ b: Board) {
        if let last = lastLevel, b.stats.level > last { levelUps += 1; Sound.levelUp() }
        lastLevel = b.stats.level
        nowOpen = b.accounts.reduce(0) { $0 + $1.counts.open }
        nowOverdue = b.accounts.reduce(0) { $0 + $1.counts.overdue }
        board = b
    }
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
