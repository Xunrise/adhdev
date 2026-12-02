import Foundation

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

/// Client for the cockpit daemon on 127.0.0.1. Reads are GETs; every mutation is a tool call.
public actor API {
    public static let defaultPort = 4747

    /// The `-port 4748` launch argument lands in UserDefaults; absent means the default.
    public static func port(defaults: UserDefaults = .standard) -> Int {
        let p = defaults.integer(forKey: "port")
        return p > 0 ? p : defaultPort
    }

    private let port: Int
    private let session: URLSession
    private var lastRev: String?

    public init(port: Int = API.port(), session: URLSession = .shared) {
        self.port = port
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
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!, timeoutInterval: 10)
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
