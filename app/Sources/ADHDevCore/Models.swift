import Foundation

/// `GET /api/board`. Decode with `Board.decoder` (snake_case keys).
public struct Board: Codable, Equatable, Sendable {
    public let today: String
    public let rev: String
    public let accounts: [Account]
    public let stats: Stats
    public let days: [Day]
    public let log: [LogEntry]

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }
}

public struct Account: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let color: String?
    public let counts: Counts
    public let projects: [Project]
    /// The name shown instead of `name` (the ingest owns `name`); nil or blank means the original.
    public var displayName: String? = nil
    public var settings: AccountSettings? = nil
    public var id: String { name }
    /// What the UI calls the account.
    public var title: String {
        let t = displayName?.trimmingCharacters(in: .whitespaces) ?? ""
        return t.isEmpty ? name : t
    }
}

/// `settings` of a board account. Every field is nil when unset; payloads without it still decode.
public struct AccountSettings: Codable, Equatable, Sendable {
    public var kind, status, description, contacts, palaver, notionClient, jiraMode, jiraSite, dueEdits: String?
    public var archiveDays: Int?
    public var defaultRepo: String?
}
extension AccountSettings { public static let empty = AccountSettings() }

/// `settings` of a board project. Nil means "inherit from the account" where the field can inherit.
public struct ProjectSettings: Codable, Equatable, Sendable {
    public var description, status, start, endDate, tags, contacts, palaver, notionProject, repo, jiraMode, jql, dueEdits: String?
    public var archiveDays: Int?
    public var importTarget: String?
}
extension ProjectSettings { public static let empty = ProjectSettings() }

public struct Counts: Codable, Equatable, Sendable {
    public let open: Int
    public let overdue: Int
    public let waiting: Int
    public let done: Int
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let items: [Item]
    public var settings: ProjectSettings? = nil
    public var id: String { name }
}

public struct Item: Codable, Equatable, Identifiable, Sendable {
    /// Unknown daemon statuses decode as `.other` so a new status never breaks the whole board.
    public enum Status: Equatable, Hashable, Codable, Sendable {
        case todo, doing, backlog, waiting, done
        case other(String)

        public init(_ raw: String) {
            switch raw {
            case "todo": self = .todo
            case "doing": self = .doing
            case "backlog": self = .backlog
            case "waiting": self = .waiting
            case "done": self = .done
            default: self = .other(raw)
            }
        }

        public var raw: String {
            switch self {
            case .todo: "todo"
            case .doing: "doing"
            case .backlog: "backlog"
            case .waiting: "waiting"
            case .done: "done"
            case .other(let s): s
            }
        }

        public init(from decoder: Decoder) throws { self.init(try decoder.singleValueContainer().decode(String.self)) }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(raw)
        }
    }
    /// `adhd:KEY` or `source:ext_id`.
    public let ref: String
    public let source: String
    public let title: String
    public let status: Status
    public let due: String?
    public let url: String?
    public let doneAt: String?
    /// Linked or own ticket key.
    public let ticket: String?
    public let priority: Int?
    public let overdue: Bool
    public let dueThisWeek: Bool
    /// Workflow fields; nil on tickets without a workflow and on old daemons.
    @Lossy public var phase: Phase? = nil
    public var ready: Bool? = nil
    public var confirmed: Bool? = nil
    public var `where`: Where? = nil
    public var id: String { ref }
    public var isDone: Bool { status == .done }
}

public struct Stats: Codable, Equatable, Sendable {
    public let xp: Int
    public let level: Int
    public let xpInto: Int
    public let xpNext: Int
    public let streak: Int
    public let bestStreak: Int
    public let xpToday: Int
    public let doneToday: Int
    public let focusToday: Int

    /// 0...1 progress through the current level.
    public var levelProgress: Double { xpNext > 0 ? min(1, Double(xpInto) / Double(xpNext)) : 0 }
}

public struct Day: Codable, Equatable, Identifiable, Sendable {
    public let day: String
    public let xp: Int
    public let done: Int
    public let focus: Int
    public var id: String { day }
}

public struct LogEntry: Codable, Equatable, Sendable {
    public let at: String
    public let kind: String
    public let ref: String
    public let xp: Int
    public let title: String
}

/// `ticket.get` / `ticket.comment` / `ticket.close`. Statuses stay strings so a new daemon value never breaks the view.
public struct TicketDetail: Codable, Equatable, Sendable {
    public let key: String
    public let repo: String
    public let title: String
    public let body: String
    public let status: String
    public let priority: Int
    public let project: String?
    public let cluster: String?
    public let blockedBy: String?
    public let links: [TicketLink]
    public let events: [TicketEvent]
    @Lossy public var phase: Phase? = nil
    public var ready: Bool? = nil
    public var confirmed: Bool? = nil
    public var `where`: Where? = nil

    /// Ticket statuses the status chips offer.
    public static let statuses = ["backlog", "todo", "doing", "done", "canceled"]
    public var isClosed: Bool { status == "done" || status == "canceled" }
}

public struct TicketLink: Codable, Equatable, Hashable, Sendable {
    public let kind: String?
    public let ref: String?
    public let title: String?
    public let path: String?
    public let why: String?
}

public struct TicketEvent: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let kind: String
    public let text: String
    public let at: String
    public let session: String?
}

/// One row of `project.list`.
public struct ProjectInfo: Codable, Equatable, Hashable, Sendable {
    public let name: String
    /// Home repo and how it ships; nil on old daemons and projects without a repo.
    public var repo: String? = nil
    public var repoPath: String? = nil
    public var defaultBranch: String? = nil
    /// `local` | `pr`
    public var shipMode: String? = nil
    public var afterShip: String? = nil
}

/// `ticket.add` answer (only the key matters).
public struct CreatedTicket: Codable, Equatable, Sendable { public let key: String }
/// `item.mirror` answer.
public struct Mirrored: Codable, Equatable, Sendable { public let ticket: String }

/// One row of `ticket.list`, as the Tickets screen shows it.
public struct TicketRow: Decodable, Sendable, Identifiable, Hashable {
    public let key: String
    public let title: String
    public let status: String
    public let priority: Int
    public let project: String?
    public let cluster: String?
    public let rank: Double
    public let updated: String
    public var id: String { key }

    public init(key: String, title: String = "", status: String, priority: Int = 3, project: String? = nil,
                cluster: String? = nil, rank: Double = 0, updated: String = "") {
        self.key = key; self.title = title; self.status = status; self.priority = priority
        self.project = project; self.cluster = cluster; self.rank = rank; self.updated = updated
    }
}

public extension String {
    /// The ticket key of an `adhd:KEY` ref; also reads the legacy `cockpit:KEY` prefix (old rows). Nil for other refs.
    var ticketKey: String? {
        for p in ["adhd:", "cockpit:"] where hasPrefix(p) { return String(dropFirst(p.count)) }
        return nil
    }
}

// MARK: - Workflow

public enum Phase: String, CaseIterable, Codable, Equatable, Hashable, Sendable { case proto, spec, plan, build, ship }

/// Decodes an unknown or null raw value as nil, so a new daemon phase never breaks a board.
@propertyWrapper
public struct Lossy<T: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var wrappedValue: T?
    public init(wrappedValue: T?) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws { wrappedValue = try? decoder.singleValueContainer().decode(T.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}
extension KeyedDecodingContainer {
    func decode<T>(_ type: Lossy<T>.Type, forKey key: Key) throws -> Lossy<T> {
        try decodeIfPresent(type, forKey: key) ?? Lossy(wrappedValue: nil)
    }
}

/// `ticket.where`: where a ticket's code is in git.
public struct Where: Codable, Equatable, Hashable, Sendable {
    public struct PR: Codable, Equatable, Hashable, Sendable {
        public let number: Int
        public let state: String
    }
    public let branch: String
    public let worktree: String?
    public let ahead: Int
    public let merged: Bool
    public let pr: PR?
    /// The repo's default branch.
    public let `default`: String
    /// `proto` | `unshipped` | `pr_open` | `shipped` | `leftover`
    public let state: String
}

/// `project.loose_ends`.
public struct LooseEnds: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Hashable, Sendable {
        public let repo: String
        public let repoPath: String
        public let branch: String
        public let worktree: String?
        public let ahead: Int
        public let dirty: Bool
        public let age: String
        public let key: String?
        public let project: String
        /// What a forced clean-up throws away, for the confirmation: "3 commits and uncommitted changes".
        public var loss: String {
            var parts: [String] = []
            if ahead > 0 { parts.append("\(ahead) commit\(ahead == 1 ? "" : "s")") }
            if dirty { parts.append("uncommitted changes") }
            return parts.isEmpty ? "this branch" : parts.joined(separator: " and ")
        }
    }
    public struct Doing: Codable, Equatable, Hashable, Sendable {
        public let key: String
        public let title: String
        public let session: String?
        public let since: String
    }
    public let scanned: String
    public var isEmpty: Bool { unmerged.isEmpty && merged.isEmpty && doing.isEmpty }
    public let unmerged: [Row]
    public let merged: [Row]
    public let doing: [Doing]
}
