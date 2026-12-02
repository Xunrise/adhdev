import Foundation

/// `GET /api/fights` and `GET /api/acp/:key`. Decode with `Board.decoder` (snake_case keys). Everything the daemon
/// may leave out is optional: a solo boss's session card is just `{"state": "solo"}`.

public enum SessionState: Equatable, Hashable, Sendable, Codable {
    case starting, working, turn, needs, ended, solo, none
    case other(String)

    public init(_ raw: String) {
        switch raw {
        case "starting": self = .starting
        case "working": self = .working
        case "turn": self = .turn
        case "needs": self = .needs
        case "ended": self = .ended
        case "solo": self = .solo
        case "none": self = .none
        default: self = .other(raw)
        }
    }
    public init(from decoder: Decoder) throws { self.init(try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
    public var raw: String {
        switch self {
        case .starting: "starting"
        case .working: "working"
        case .turn: "turn"
        case .needs: "needs"
        case .ended: "ended"
        case .solo: "solo"
        case .none: "none"
        case .other(let s): s
        }
    }
}

public struct Objectives: Codable, Equatable, Sendable {
    public let done: Int
    public let total: Int
}

public struct Segment: Codable, Equatable, Sendable {
    /// say | status | ask | warn | error | quest | adventure
    public let kind: String
    public let text: String
}

public struct PermissionOption: Codable, Equatable, Hashable, Sendable {
    public let optionId: String
    public let name: String
    public let kind: String?
    public var isAllow: Bool { (kind ?? "").hasPrefix("allow") }
}

public struct Permission: Codable, Equatable, Sendable {
    public let title: String?
    public let kind: String?
    public let options: [PermissionOption]
}

public struct Context: Codable, Equatable, Sendable {
    public let used: Int
    public let size: Int
    /// True when read from the transcript instead of the agent's usage update.
    public let estimated: Bool?
}

/// What the fights list carries per boss: enough for the top-bar cards.
public struct Card: Decodable, Equatable, Sendable {
    public let state: SessionState
    public let status: String?
    public let segments: [Segment]
    public let permission: Permission?
    public let context: Context?
    public let error: String?

    enum CodingKeys: String, CodingKey { case state, status, segments, permission, context, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(SessionState.self, forKey: .state)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        segments = try c.decodeIfPresent([Segment].self, forKey: .segments) ?? []
        permission = try c.decodeIfPresent(Permission.self, forKey: .permission)
        context = try c.decodeIfPresent(Context.self, forKey: .context)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct Boss: Decodable, Equatable, Identifiable, Sendable {
    public let key: String
    public let title: String
    public let project: String?
    public let priority: Int
    public let status: String
    /// A Claude session runs (or is stored); false for a solo boss.
    public let agent: Bool
    public let joined: String
    public let objectives: Objectives
    public let session: Card
    public var id: String { key }
}

public struct Fight: Decodable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let created: String
    public let bosses: [Boss]
}

public struct ToolCall: Decodable, Equatable, Sendable {
    public let id: String
    public let title: String?
    public let kind: String?
    /// pending | in_progress | completed | failed
    public let status: String?
}

public struct SessionLogEntry: Decodable, Equatable, Sendable {
    /// user | status | say | ask | warn | error | quest | adventure | tool | answer | turn | note
    public let role: String
    public let text: String?
    public let at: String?
}

/// The full per-session view: `GET /api/acp/:key` and the answer of every ACP route. A ticket without a session
/// is `{"key": ..., "state": "none"}`, hence the optionals.
public struct SessionView: Decodable, Equatable, Sendable {
    public let key: String
    public let session: String?
    public let state: SessionState
    public let message: String?
    public let segments: [Segment]
    public let status: String?
    public let tools: [ToolCall]
    public let permission: Permission?
    public let context: Context?
    public let log: [SessionLogEntry]
    public let stopReason: String?
    public let error: String?
    /// For an ended session: the first action can resume it.
    public let resumable: Bool?

    enum CodingKeys: String, CodingKey { case key, session, state, message, segments, status, tools, permission, context, log, stopReason, error, resumable }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        session = try c.decodeIfPresent(String.self, forKey: .session)
        state = try c.decode(SessionState.self, forKey: .state)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        segments = try c.decodeIfPresent([Segment].self, forKey: .segments) ?? []
        status = try c.decodeIfPresent(String.self, forKey: .status)
        tools = try c.decodeIfPresent([ToolCall].self, forKey: .tools) ?? []
        permission = try c.decodeIfPresent(Permission.self, forKey: .permission)
        context = try c.decodeIfPresent(Context.self, forKey: .context)
        log = try c.decodeIfPresent([SessionLogEntry].self, forKey: .log) ?? []
        stopReason = try c.decodeIfPresent(String.self, forKey: .stopReason)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        resumable = try c.decodeIfPresent(Bool.self, forKey: .resumable)
    }
}
