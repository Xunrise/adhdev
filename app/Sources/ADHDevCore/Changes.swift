import Foundation

/// What the daemon's `code.lines` says about a buffer: per line, how it differs from HEAD and who last wrote it.
/// Lines are 0-based; `blame` has one entry per buffer line.
public struct LineChanges: Decodable, Equatable, Sendable {
    public enum Kind: Sendable { case added, modified }

    public struct Commit: Decodable, Equatable, Sendable {
        public let author: String
        public let time: Double
        public let summary: String
    }

    public let lines: Int
    public let added: Set<Int>
    public let modified: Set<Int>
    /// Lines with removed text just above them.
    public let deleted: Set<Int>
    public let blame: [String?]
    public let commits: [String: Commit]

    public init(lines: Int, added: Set<Int> = [], modified: Set<Int> = [], deleted: Set<Int> = [], blame: [String?] = [], commits: [String: Commit] = [:]) {
        self.lines = lines
        self.added = added
        self.modified = modified
        self.deleted = deleted
        self.blame = blame
        self.commits = commits
    }

    public func kind(of line: Int) -> Kind? { added.contains(line) ? .added : modified.contains(line) ? .modified : nil }

    public var isEmpty: Bool { added.isEmpty && modified.isEmpty && deleted.isEmpty }

    /// The line shown at the caret: who changed it and when, or that it is not committed yet.
    public func blameText(line: Int, now: Date = Date()) -> String? {
        guard line >= 0, line < lines else { return nil }
        guard line < blame.count, let sha = blame[line], let c = commits[sha] else {
            return kind(of: line) != nil ? "You · not committed yet" : nil
        }
        return "\(c.author), \(Self.age(of: Date(timeIntervalSince1970: c.time), now: now)) · \(c.summary)"
    }

    /// "just now", "5 minutes ago", "3 days ago", "2 months ago": one unit, the largest that fits.
    public static func age(of then: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(then))
        let units: [(Double, String)] = [(365 * 86400, "year"), (30 * 86400, "month"), (7 * 86400, "week"), (86400, "day"), (3600, "hour"), (60, "minute")]
        for (size, name) in units where s >= size {
            let n = Int(s / size)
            return "\(n) \(name)\(n == 1 ? "" : "s") ago"
        }
        return "just now"
    }
}
