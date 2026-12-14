import Foundation

/// What a Waypoint case already holds, decoded from `GET /api/cases/:id`: only the ids the feed needs.
public struct WaypointCase: Decodable, Equatable, Sendable {
    public struct Item: Decodable, Equatable, Sendable {
        public let id: String
        public let by: String?
        public let parent: String?
        public init(id: String, by: String? = nil, parent: String? = nil) { (self.id, self.by, self.parent) = (id, by, parent) }
    }
    public let bounties: [Item]
    public let trail: [Item]?

    public init(bounties: [Item] = [], trail: [Item]? = nil) { (self.bounties, self.trail) = (bounties, trail) }
}

/// A Waypoint case action, as `POST /api/cases/:id/actions` takes it (`{action, by}`).
public enum WaypointAction: Encodable, Equatable, Sendable {
    public struct Note: Encodable, Equatable, Sendable { public let id, by, at, text: String }
    public struct Bounty: Encodable, Equatable, Sendable {
        public let id: String
        public let n: Int
        public let question, origin, why, state: String
        public let evidence: [String]
        public let notes: [Note]
    }
    public struct BountyPatch: Encodable, Equatable, Sendable {
        public let question, state, why: String
        public let notes: [Note]
    }
    public struct View: Encodable, Equatable, Sendable { public let type, ref: String }
    public struct TrailNode: Encodable, Equatable, Sendable {
        public let id: String
        public let parent: String?
        public let by, at, kind, label: String
        public let view: View?
    }

    case addBounty(Bounty)
    case updateBounty(id: String, patch: BountyPatch)
    case addTrailNode(TrailNode)
    case setTrailHead(by: String, id: String)
    case batch([WaypointAction])

    private enum Key: String, CodingKey { case type, bounty, id, patch, node, by, actions }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .addBounty(let b): try c.encode("addBounty", forKey: .type); try c.encode(b, forKey: .bounty)
        case .updateBounty(let id, let p): try c.encode("updateBounty", forKey: .type); try c.encode(id, forKey: .id); try c.encode(p, forKey: .patch)
        case .addTrailNode(let n): try c.encode("addTrailNode", forKey: .type); try c.encode(n, forKey: .node)
        case .setTrailHead(let by, let id): try c.encode("setTrailHead", forKey: .type); try c.encode(by, forKey: .by); try c.encode(id, forKey: .id)
        case .batch(let a): try c.encode("batch", forKey: .type); try c.encode(a, forKey: .actions)
        }
    }
}

/// Keeps a ticket's Waypoint case in step with ADHDev, one way: the ticket's notes become bounties, and My path
/// becomes the person's trail in the evidence drawer.
public enum WaypointFeed {
    /// Ids ADHDev owns in the case.
    static func bountyID(_ note: Note) -> String { "adhd-note-\(note.id)" }
    static func stepID(_ step: Int) -> String { "adhd-v-\(step)" }
    static let startID = "adhd-start"

    /// All ✓ is solved, some ✓ is chasing, none (or no lines) is open.
    public static func state(_ note: Note) -> String {
        let ok = note.lines.filter { $0.mark == "ok" }.count
        return !note.lines.isEmpty && ok == note.lines.count ? "solved" : ok > 0 ? "chasing" : "open"
    }

    /// One batch that brings `existing` up to date. Bounties are added or updated (a re-run only updates); trail steps
    /// are keyed by their step number in the whole walk, so steps that fell off the path stay where they are and only
    /// new ones are added. `symbol` names the function at a (path, 0-based line).
    public static func actions(notes: [Note], path: VisitPath, symbol: (String, Int) -> String?, existing: WaypointCase,
                               by me: String, at now: String) -> WaypointAction {
        var out: [WaypointAction] = []

        let bounties = Set(existing.bounties.map(\.id))
        for (i, note) in notes.filter({ !$0.away }).enumerated() {
            let id = bountyID(note)
            let lines = note.lines.enumerated().map { j, l in WaypointAction.Note(id: "\(id)-\(j)", by: me, at: now, text: "\(l.glyph) \(l.text)") }
            if bounties.contains(id) {
                out.append(.updateBounty(id: id, patch: .init(question: note.title, state: state(note), why: note.label, notes: lines)))
            } else {
                out.append(.addBounty(.init(id: id, n: i + 1, question: note.title, origin: note.by == "claude" ? "claude" : "person",
                                            why: note.label, state: state(note), evidence: [], notes: lines)))
            }
        }

        guard !path.visits.isEmpty else { return .batch(out) }
        let trail = existing.trail ?? []
        let nodes = Set(trail.map(\.id))
        let start = trail.first { $0.by == me && $0.parent == nil }?.id ?? startID
        if !nodes.contains(start) {
            out.append(.addTrailNode(.init(id: start, parent: nil, by: me, at: now, kind: "start", label: "Review", view: nil)))
        }
        for (i, v) in path.visits.enumerated() {
            let step = path.dropped + i
            let id = stepID(step)
            guard !nodes.contains(id) else { continue }
            let before = stepID(step - 1)
            let parent = i > 0 || nodes.contains(before) ? before : start
            let line = (v.symbolLine ?? 0) + 1
            let name = v.path.split(separator: "/").last.map(String.init) ?? v.path
            let label = (v.symbolLine.flatMap { symbol(v.path, $0) }.map { "\($0) · " } ?? "") + "\(name):\(line)"
            out.append(.addTrailNode(.init(id: id, parent: parent, by: me, at: now, kind: "open", label: label,
                                           view: .init(type: "code", ref: "\(v.path):\(line)"))))
        }
        out.append(.setTrailHead(by: me, id: stepID(path.dropped + path.visits.count - 1)))
        return .batch(out)
    }
}
