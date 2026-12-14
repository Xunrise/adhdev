import Foundation

/// What the workbench shows for a ticket: Plan (the Shape conversation), Code, or Review (the same editor, its own
/// place and state).
public enum WorkMode: Int, CaseIterable, Sendable {
    case plan, code, review

    public var label: String { ["Plan", "Code", "Review"][rawValue] }
    /// The key after the leader (␣p, ␣c, ␣r).
    public var leaderKey: Character { ["p", "c", "r"][rawValue] }
    /// What the role band and the ticket chip say about the work: planning, implementing or reviewing.
    public var role: String { ["Planning", "Implementing", "Reviewing"][rawValue] }

    public static func forLeader(_ key: Character) -> WorkMode? { allCases.first { $0.leaderKey == key } }
    /// ⌘1 to ⌘3.
    public static func forDigit(_ digit: Int) -> WorkMode? { allCases.first { $0.rawValue + 1 == digit } }
}

/// No task: the unit with no ticket. It has the three modes like any ticket (Plan is the board) and explores a repo.
public enum NoTask {
    /// Its id in `Workspace`, the switcher and the screen.
    public static let unit = "none"

    /// What the daemon's workbench tools take in place of a ticket key: a repo by name.
    public static func key(repo: String) -> String { "repo:" + repo }

    /// The repo No task explores: the project of the most recently active ticket that has one (`recentProjects`, newest
    /// first), else the first project with a repo path. Nil when no project has one.
    public static func repo(recentProjects: [String], projects: [ProjectInfo]) -> String? {
        let withRepo = projects.filter { $0.repoPath != nil && $0.repo != nil }
        for name in recentProjects { if let r = withRepo.first(where: { $0.name == name })?.repo { return r } }
        return withRepo.first?.repo
    }
}

/// The repo picker: which repo a unit's Code and Review work in. A choice is a project's repo name, or an absolute folder
/// path; no choice is the automatic one (a ticket's project, No task's most recent project).
public struct RepoPicker: Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        case automatic
        case project(name: String, repo: String, path: String)
        case folder
    }

    public let items: [Item]
    public private(set) var index: Int

    /// Automatic, then the projects that have a repo, then "Choose folder…"; `current` (the unit's choice) starts selected.
    public static func open(projects: [ProjectInfo], current: String?) -> RepoPicker {
        let withRepo = projects.compactMap { p -> Item? in
            guard let repo = p.repo, let path = p.repoPath else { return nil }
            return .project(name: p.name, repo: repo, path: path)
        }
        let items = [Item.automatic] + withRepo + [.folder]
        let at = current.flatMap { c in items.firstIndex { $0.choice == c } } ?? 0
        return RepoPicker(items: items, index: at)
    }

    private init(items: [Item], index: Int) { self.items = items; self.index = index }

    public var selected: Item { items[index] }
    public mutating func move(by step: Int) { index = min(max(index + step, 0), items.count - 1) }

    /// The folder's own name for a path choice, else the repo name.
    public static func label(_ choice: String) -> String { choice.hasPrefix("/") ? (choice as NSString).lastPathComponent : choice }
}

extension RepoPicker.Item {
    /// What is stored for the unit: the repo name or folder path; nil for automatic and for "Choose folder…" (which asks).
    public var choice: String? {
        if case .project(_, let repo, _) = self { return repo }
        return nil
    }
}

/// Where a ticket's editor was left in one mode.
public struct WorkState: Equatable, Sendable {
    public var file: String
    /// The scroll view's vertical offset.
    public var scroll: Double
    /// UTF-16 offset of the caret.
    public var cursor: Int
    /// 0-based caret line, for the switcher's "last focus".
    public var line: Int

    public init(file: String, scroll: Double = 0, cursor: Int = 0, line: Int = 0) {
        self.file = file; self.scroll = scroll; self.cursor = cursor; self.line = line
    }
}

/// The tickets worked on this session: each one's mode and per-mode editor state, and the most-recent-first order.
public struct Workspace: Equatable, Sendable {
    public private(set) var mru: [String] = []
    private var modes: [String: WorkMode] = [:]
    private var states: [String: [WorkMode: WorkState]] = [:]
    private var visited: [String: Set<WorkMode>] = [:]
    private var seen: [String: Date] = [:]

    public init() {}

    /// A ticket with no history opens in Code.
    public func mode(of ticket: String) -> WorkMode { modes[ticket] ?? .code }
    public func visitedModes(_ ticket: String) -> Set<WorkMode> { visited[ticket] ?? [] }
    public func lastSeen(_ ticket: String) -> Date? { seen[ticket] }

    /// Works on a ticket now: it goes to the front, and its mode counts as visited.
    public mutating func enter(_ ticket: String, at date: Date = Date()) {
        mru.removeAll { $0 == ticket }
        mru.insert(ticket, at: 0)
        seen[ticket] = date
        visited[ticket, default: []].insert(mode(of: ticket))
    }

    public mutating func setMode(_ mode: WorkMode, for ticket: String) {
        modes[ticket] = mode
        visited[ticket, default: []].insert(mode)
    }

    public mutating func save(_ state: WorkState, ticket: String, mode: WorkMode) { states[ticket, default: [:]][mode] = state }

    /// The saved state of a ticket's mode, or nil when there is none or its file is gone from the repo.
    public func restore(ticket: String, mode: WorkMode, files: [String]) -> WorkState? {
        guard let s = states[ticket]?[mode], files.contains(s.file) else { return nil }
        return s
    }

    /// "Last: code · lib.rs, line 42": where the ticket's current mode was left, for the switcher.
    public func lastFocus(_ ticket: String) -> String {
        let m = mode(of: ticket)
        if m == .plan { return "Last: planning" }
        guard let s = states[ticket]?[m] else { return "Last: \(m.label.lowercased()), nothing open yet" }
        return "Last: \(m.label.lowercased()) · \(s.file.split(separator: "/").last.map(String.init) ?? s.file), line \(s.line + 1)"
    }

    /// The state as saved, for the switcher's preview (the file may have been deleted since).
    public func state(ticket: String, mode: WorkMode) -> WorkState? { states[ticket]?[mode] }
}

/// ⌥Tab: which tickets the HUD offers, and which tile is selected.
public struct Switcher: Equatable, Sendable {
    public let items: [String]
    public private(set) var index: Int

    /// The tickets worked on first (most recent first, the current one in front), then the board's recent ones.
    /// Nil when there is nothing to switch to.
    public static func open(current: String?, mru: [String], recent: [String], limit: Int = Tuning.Shell.switcherLimit) -> Switcher? {
        var items: [String] = []
        for k in [current].compactMap({ $0 }) + mru + recent where !items.contains(k) { items.append(k) }
        items = Array(items.prefix(limit))
        // From a ticket the first stop is the one before it; from elsewhere it is the most recent.
        return items.count > (current == nil ? 0 : 1) ? Switcher(items: items, index: current == nil ? 0 : 1) : nil
    }

    /// Whether `count` tiles (one of them selected) fit a window `width` wide; if not, the HUD is a vertical list.
    public static func tilesFit(count: Int, width: Double) -> Bool {
        typealias T = Tuning.Shell
        guard count > 0 else { return true }
        let tiles = Double(count - 1) * T.switcherTile + T.switcherTileSelected + Double(count - 1) * T.switcherGap
        return tiles + 2 * T.switcherPad + 2 * T.switcherMargin <= width
    }

    private init(items: [String], index: Int) { self.items = items; self.index = index }

    public var selected: String { items[index] }
    public mutating func advance(by step: Int) { index = ((index + step) % items.count + items.count) % items.count }
}
