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
    public var id: String { name }
}

public struct Counts: Codable, Equatable, Sendable {
    public let open: Int
    public let overdue: Int
    public let waiting: Int
    public let done: Int
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let items: [Item]
    public var id: String { name }
}

public struct Item: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case todo, doing, backlog, waiting, done }
    /// `cockpit:KEY` or `source:ext_id`.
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
