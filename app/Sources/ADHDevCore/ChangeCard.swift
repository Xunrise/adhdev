import Foundation

/// A session's route as the daemon serves it. Only what the change cards need is read; unknown fields are ignored.
public struct RouteGraph: Decodable, Equatable, Sendable {
    public struct Change: Decodable, Equatable, Sendable {
        public let text: String
        public let status: String
        public let unasked: Bool
        public let found: Bool
    }
    public struct Node: Decodable, Equatable, Sendable {
        public let id: String
        public let kind: String
        public let turn: Int?
        public let text: String?
        public let headline: String?
        public let changes: [Change]?
        /// For evidence nodes: ok, found or missing.
        public let ev: String?
        /// A leg's `so far:` line, and the ticket phase the node happened in.
        public var soFar: String? = nil
        public var phase: String? = nil
        public var at: String? = nil
        /// A `branch` node: the child ticket, and the headlines of its legs. `text` is its title.
        public var key: String? = nil
        public var legs: [String]? = nil
        /// In a branch's route: a step of the parent, before the branch point.
        public var inherited: Bool? = nil
    }
    public struct Edge: Decodable, Equatable, Sendable {
        public let from: String
        public let to: String
        public let kind: String
    }
    public let nodes: [Node]
    public let edges: [Edge]
    /// The ticket this session branched from.
    public var parent: String? = nil

    public init(nodes: [Node], edges: [Edge], parent: String? = nil) { self.nodes = nodes; self.edges = edges; self.parent = parent }

    /// The route without the boxes of branches off it: they hang off the layout, they are not part of it.
    var withoutBranches: RouteGraph {
        let gone = Set(nodes.filter { $0.kind == "branch" }.map(\.id))
        return RouteGraph(nodes: nodes.filter { !gone.contains($0.id) }, edges: edges.filter { !gone.contains($0.to) }, parent: parent)
    }
}

/// What a turn changed, as the chat shows it after that turn's reply.
public struct ChangeCard: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public enum Tag: Equatable, Sendable { case none, notAsked, foundByClaude }
        public enum Tone: Equatable, Sendable { case ok, warn }
        public let text: String
        public let status: String
        public let tag: Tag
        public let tone: Tone
    }
    public static let maxRows = 4

    public let turn: Int
    public let headline: String
    public let rows: [Row]
    /// What Claude checked, from the leg's evidence edges.
    public let evidence: [String]

    static func row(_ c: RouteGraph.Change) -> Row {
        let s = c.status.lowercased()
        return Row(text: c.text, status: c.status, tag: c.unasked ? .notAsked : c.found ? .foundByClaude : .none,
                   tone: ["shipped", "ready", "done"].contains { s.hasPrefix($0) } ? .ok : .warn)
    }

    /// One card per leg that has changes, by turn.
    public static func cards(from route: RouteGraph) -> [Int: ChangeCard] {
        let evs = Dictionary(route.nodes.filter { $0.kind == "ev" }.map { ($0.id, $0.text ?? "") }, uniquingKeysWith: { a, _ in a })
        var out: [Int: ChangeCard] = [:]
        for n in route.nodes where n.kind == "leg" {
            guard let turn = n.turn, let changes = n.changes, !changes.isEmpty else { continue }
            let rows = changes.prefix(maxRows).map(row)
            let evidence = route.edges.filter { $0.kind == "evidence" && $0.from == n.id }.compactMap { evs[$0.to] }
            out[turn] = ChangeCard(turn: turn, headline: n.headline ?? "", rows: rows, evidence: evidence)
        }
        return out
    }
}

public enum ChangesBlock {
    /// `reply` without its first fenced `changes` block; untouched when there is none or it never closes.
    public static func strip(_ reply: String) -> String {
        var lines = reply.components(separatedBy: "\n")
        guard let open = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "```changes" }),
              let close = lines[(open + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "```" })
        else { return reply }
        lines.removeSubrange(open...close)
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
