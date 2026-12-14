import Foundation

/// Who wrote each line of the open file, as the daemon's `code.provenance` answers it: one entry per editor line.
public struct Provenance: Decodable, Equatable, Sendable {
    public enum Who: String, Decodable, Sendable { case claude, you }
    public struct Line: Decodable, Equatable, Sendable {
        public let who: Who
        public let sha: String?
    }

    public let lines: [Line]
    /// What it blamed on, for the legend: "wishlang journal · …" or "commits with a Claude co-author".
    public let source: String?

    /// The writer of a 1-based source line; nil past the end (a buffer edited since the answer came in).
    public func who(line: Int) -> Who? { lines.indices.contains(line - 1) ? lines[line - 1].who : nil }
}
