import Foundation

/// The language server protocol's positions and locations, decoded from the untyped JSON the client works with
/// (`JSONSerialization`). Lines and characters are 0-based, characters UTF-16, as in `TextLines`.
public enum LSP {
    public struct Position: Equatable, Comparable, Sendable {
        public var line: Int
        public var character: Int
        public init(line: Int, character: Int) { (self.line, self.character) = (line, character) }
        public static func < (a: Position, b: Position) -> Bool { (a.line, a.character) < (b.line, b.character) }
    }

    /// An LSP `Range` (named apart from Swift's).
    public struct Span: Equatable, Sendable {
        public var start: Position
        public var end: Position
        public init(start: Position, end: Position) { (self.start, self.end) = (start, end) }
    }

    public struct Location: Equatable, Sendable {
        public var uri: String
        public var span: Span
        public init(uri: String, span: Span) { (self.uri, self.span) = (uri, span) }
    }

    // MARK: Decoding

    public static func position(_ any: Any?) -> Position? {
        guard let p = any as? [String: Any], let line = p["line"] as? Int, let character = p["character"] as? Int else { return nil }
        return Position(line: line, character: character)
    }

    public static func span(_ any: Any?) -> Span? {
        guard let r = any as? [String: Any], let s = position(r["start"]), let e = position(r["end"]) else { return nil }
        return Span(start: s, end: e)
    }

    /// `Location`, `Location[]` or `LocationLink[]`; anything else is none.
    public static func locations(_ any: Any?) -> [Location] {
        let list = any as? [[String: Any]] ?? (any as? [String: Any]).map { [$0] } ?? []
        return list.compactMap { l in
            guard let uri = (l["uri"] ?? l["targetUri"]) as? String,
                  let range = span(l["range"] ?? l["targetSelectionRange"] ?? l["targetRange"]) else { return nil }
            return Location(uri: uri, span: range)
        }
    }
}
