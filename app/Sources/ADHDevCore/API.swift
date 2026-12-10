import Foundation

public struct Repo: Codable, Equatable, Sendable { public let name: String; public let path: String }

public enum APIError: Error, Equatable, LocalizedError {
    /// The daemon answered with a non-2xx status; `message` is its `{"error": msg}` when present.
    case server(status: Int, message: String)
    case transport(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .server(_, let m): m
        case .transport(let m): "daemon unreachable: \(m)"
        case .decoding(let m): "unexpected response: \(m)"
        }
    }
}

/// Client for the adhd daemon on 127.0.0.1. Reads are GETs; every mutation is a tool call.
public actor API {
    public static let defaultPort = 4747

    /// The `-port 4748` launch argument lands in UserDefaults; absent means the default.
    public static func port(defaults: UserDefaults = .standard) -> Int {
        let p = defaults.integer(forKey: "port")
        return p > 0 ? p : defaultPort
    }

    private let port: Int
    private let session: URLSession
    private let timeout: TimeInterval
    private var lastRev: String?
    private var lastFights: Data?

    /// `timeout` is per request: a workbench run (cargo) needs far more than the default.
    public init(port: Int = API.port(), session: URLSession = .shared, timeout: TimeInterval = 10) {
        self.port = port
        self.timeout = timeout
        self.session = session
    }

    /// One poll: the board (nil when its `rev` is unchanged; the body is then not decoded as a board) and the live
    /// fields, which `rev` ignores and which are therefore read from every response.
    public struct Poll: Sendable {
        public let board: Board?
        public let live: Live
    }

    public func poll() async throws -> Poll {
        let data = try await send("GET", "api/board", body: nil)
        let live = try decode(Live.self, from: data, decoder: Board.decoder)
        if live.rev == lastRev { return Poll(board: nil, live: live) }
        let board = try decode(Board.self, from: data, decoder: Board.decoder)
        lastRev = live.rev
        return Poll(board: board, live: live)
    }

    /// The board, or nil when its `rev` is unchanged since the last call.
    public func board() async throws -> Board? { try await poll().board }

    /// Ended focus blocks, newest first. An older daemon without the route yields none.
    public func focusHistory(limit: Int = 1000) async throws -> [FocusBlock] {
        do {
            return try decode([FocusBlock].self, from: try await send("GET", "api/focus/history?limit=\(limit)", body: nil), decoder: Board.decoder)
        } catch APIError.server(404, _) { return [] }
    }

    /// Finished rounds, newest first, with their breakdown.
    public func rounds(limit: Int = 1) async throws -> [RoundRecord] {
        try decode([RoundRecord].self, from: try await send("GET", "api/rounds?limit=\(limit)", body: nil), decoder: Board.decoder)
    }

    /// Open fights, or nil when the body is byte-identical to the last answer (the daemon offers no `rev` here).
    public func fights() async throws -> [Fight]? {
        let data = try await send("GET", "api/fights", body: nil)
        if data == lastFights { return nil }
        let fights = try decode([Fight].self, from: data, decoder: Board.decoder)
        lastFights = data
        return fights
    }

    /// The full view of a ticket's Claude session (`{state: "none"}` when it never had one).
    public func session(_ key: String) async throws -> SessionView {
        try decode(SessionView.self, from: try await send("GET", Self.acpPath(key, nil), body: nil), decoder: Board.decoder)
    }

    /// One page of a ticket's stored turns, newest first; `before` is a turn id. An older daemon without the route
    /// yields an empty page.
    public func thread(_ key: String, before: Int? = nil, limit: Int = 20) async throws -> ThreadPage {
        var path = Self.acpPath(key, "thread") + "?limit=\(limit)"
        if let before { path += "&before=\(before)" }
        do {
            return try decode(ThreadPage.self, from: try await send("GET", path, body: nil), decoder: Board.decoder)
        } catch APIError.server(404, _) { return ThreadPage(turns: [], more: false) }
    }

    /// The session's route; an older daemon without it yields an empty one.
    public func route(_ key: String) async throws -> RouteGraph {
        do {
            return try decode(RouteGraph.self, from: try await send("GET", Self.acpPath(key, "route"), body: nil), decoder: Board.decoder)
        } catch APIError.server(404, _) { return RouteGraph(nodes: [], edges: []) }
    }

    /// The session's notes by id; an older daemon without them yields none.
    public func notes(_ key: String) async throws -> [Note] {
        do {
            return try decode(NoteList.self, from: try await send("GET", Self.acpPath(key, "notes"), body: nil), decoder: Board.decoder).notes
        } catch APIError.server(404, _) { return [] }
    }

    /// `POST /api/acp/:key/<action>` (start, prompt, permission, cancel, stop); answers with the new view.
    public func acp(_ key: String, _ action: String, _ args: some Encodable = [String: String]()) async throws -> SessionView {
        let data = try await send("POST", Self.acpPath(key, action), body: try JSONEncoder().encode(args))
        return try decode(SessionView.self, from: data, decoder: Board.decoder)
    }

    static func acpPath(_ key: String, _ action: String?) -> String {
        let k = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        return "api/acp/\(k)" + (action.map { "/\($0)" } ?? "")
    }

    /// `ticket.recent`: read-only, so unlike `tool` it keeps the board's `rev` and the next poll can skip the board.
    public func recentTickets() async throws -> [RecentTicket] {
        try decode([RecentTicket].self, from: try await send("POST", "api/tools/ticket.recent", body: Data("{}".utf8)), decoder: Board.decoder)
    }

    /// The repos the daemon knows: name and checkout path (from `/api/state`).
    public func repos() async throws -> [Repo] {
        struct State: Decodable { let repos: [Repo] }
        return try decode(State.self, from: try await send("GET", "api/state", body: nil)).repos
    }

    /// `POST /api/tools/<name>`. A tool may change the board, so the next `board()` call always decodes.
    public func tool<T: Decodable & Sendable>(_ name: String, _ args: some Encodable = [String: String](), as: T.Type = T.self) async throws -> T {
        lastRev = nil
        let data = try await send("POST", "api/tools/\(name)", body: try JSONEncoder().encode(args))
        return try decode(T.self, from: data, decoder: Board.decoder)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> T {
        do { return try decoder.decode(type, from: data) } catch { throw APIError.decoding("\(error)") }
    }

    private func send(_ method: String, _ path: String, body: Data?) async throws -> Data {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("localhost:\(port)", forHTTPHeaderField: "Host")
        r.setValue("1", forHTTPHeaderField: "x-tk")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "content-type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: r) } catch { throw APIError.transport(error.localizedDescription) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Body: Decodable { let error: String }
            let message = (try? JSONDecoder().decode(Body.self, from: data))?.error ?? "HTTP \(status)"
            throw APIError.server(status: status, message: message)
        }
        return data
    }
}
