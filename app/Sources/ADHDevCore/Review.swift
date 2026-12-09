import Foundation

/// `focus.review`: what a focus block's window held, across sessions. Only the totals the banner shows are decoded.
public struct ReviewDigest: Decodable, Equatable, Sendable {
    public let block: Int
    public let started: String
    public let ended: String
    public let durationS: Int
    public let shipped: Int
    public let unasked: Int
    public let found: Int
    /// Titles of the pinned notes that gained evidence in the window.
    public let evidence: [String]
    public let xp: Int

    public init(block: Int, started: String, ended: String, durationS: Int, shipped: Int = 0, unasked: Int = 0, found: Int = 0, evidence: [String] = [], xp: Int = 0) {
        (self.block, self.started, self.ended, self.durationS) = (block, started, ended, durationS)
        (self.shipped, self.unasked, self.found, self.evidence, self.xp) = (shipped, unasked, found, evidence, xp)
    }
}

/// Arguments of `focus.review`.
public struct ReviewArgs: Encodable, Sendable {
    public let block: Int
    public init(block: Int) { self.block = block }
}

/// The end-of-block review: which cards the replay lights and what the banner says.
public enum Review {
    /// Pause between two cards lighting up.
    public static let step: TimeInterval = 0.25

    /// The session's own cards that happened in the block, in time order. A leg's hanging checks and the session's
    /// inherited steps are not cards of the block. Empty when the session had no turn in it.
    public static func replay(_ route: RouteGraph, _ d: ReviewDigest) -> [String] {
        guard let from = Formatting.timestamp(d.started), let to = Formatting.timestamp(d.ended) else { return [] }
        let hanging = Set(route.edges.filter { $0.kind == "evidence" }.map(\.to))
        return route.nodes.filter { n in
            guard n.inherited != true, n.kind != "branch", !hanging.contains(n.id), let at = n.at.flatMap(Formatting.timestamp) else { return false }
            return at >= from && at <= to
        }
        .sorted { ($0.at.flatMap(Formatting.timestamp) ?? .distantPast) < ($1.at.flatMap(Formatting.timestamp) ?? .distantPast) }
        .map(\.id)
    }

    /// The banner's first line: duration and the counts that are not zero. A block that held none says so.
    public static func summary(_ d: ReviewDigest) -> String {
        let parts = ["\(max(1, (d.durationS + 30) / 60)) min"]
            + [(d.shipped, "shipped"), (d.found, "found by Claude"), (d.unasked, "not asked for")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.count == 1 ? parts[0] + " · nothing landed" : parts.joined(separator: " · ")
    }

    /// The banner's evidence lines, one per pinned note that gained some.
    public static func evidence(_ d: ReviewDigest) -> [String] { d.evidence.map { "✓ \($0)" } }
}
