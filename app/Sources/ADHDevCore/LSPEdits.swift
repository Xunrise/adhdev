import Foundation

/// The language server protocol's positions and edits, decoded from the untyped JSON the client works with
/// (`JSONSerialization`), and applied to text. Lines and characters are 0-based, characters UTF-16, as in `TextLines`.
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

    public struct TextEdit: Equatable, Sendable {
        public var span: Span
        public var newText: String
        public init(span: Span, newText: String) { (self.span, self.newText) = (span, newText) }
    }

    public struct Location: Equatable, Sendable {
        public var uri: String
        public var span: Span
        public init(uri: String, span: Span) { (self.uri, self.span) = (uri, span) }
    }

    /// One file's edits of a `WorkspaceEdit`.
    public struct FileEdit: Equatable, Sendable {
        public var uri: String
        public var edits: [TextEdit]
    }

    /// A replacement in UTF-16 offsets.
    public struct Splice: Equatable, Sendable {
        public var range: Range<Int>
        public var text: String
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

    /// A `TextEdit`, or an `InsertReplaceEdit` taken as its insert range.
    public static func textEdit(_ any: Any?) -> TextEdit? {
        guard let e = any as? [String: Any], let text = e["newText"] as? String,
              let range = span(e["range"]) ?? span(e["insert"]) else { return nil }
        return TextEdit(span: range, newText: text)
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

    /// A `WorkspaceEdit`: `documentChanges` (text document edits; creating, renaming and deleting files are not taken) or
    /// `changes`, one entry per file in the order given.
    public static func workspaceEdit(_ any: Any?) -> [FileEdit] {
        guard let w = any as? [String: Any] else { return [] }
        var out: [FileEdit] = []
        func add(_ uri: String, _ edits: [TextEdit]) {
            guard !edits.isEmpty else { return }
            if let i = out.firstIndex(where: { $0.uri == uri }) { out[i].edits += edits } else { out.append(FileEdit(uri: uri, edits: edits)) }
        }
        if let changes = w["documentChanges"] as? [[String: Any]] {
            for c in changes {
                guard let doc = c["textDocument"] as? [String: Any], let uri = doc["uri"] as? String else { continue }
                add(uri, (c["edits"] as? [Any] ?? []).compactMap(textEdit))
            }
        } else if let changes = w["changes"] as? [String: Any] {
            for uri in changes.keys.sorted() { add(uri, (changes[uri] as? [Any] ?? []).compactMap(textEdit)) }
        }
        return out
    }

    // MARK: Applying

    /// The edits as UTF-16 replacements in a text with these line starts, last first: applied in this order, each leaves the
    /// offsets of the ones still to come as they were. Edits at the same place keep their order in the text (the first one
    /// given ends up first), as the protocol says.
    public static func splices(_ edits: [TextEdit], starts: [Int], length: Int) -> [Splice] {
        let resolved = edits.enumerated().map { i, e -> (Int, Splice) in
            let a = TextLines.offset(line: e.span.start.line, character: e.span.start.character, starts: starts, length: length)
            let b = TextLines.offset(line: e.span.end.line, character: e.span.end.character, starts: starts, length: length)
            return (i, Splice(range: a..<max(a, b), text: e.newText))
        }
        return resolved.sorted { ($0.1.range.lowerBound, $0.0) > ($1.1.range.lowerBound, $1.0) }.map(\.1)
    }

    public static func apply(_ edits: [TextEdit], to text: String) -> String {
        let ns = NSMutableString(string: text)
        for s in splices(edits, starts: TextLines.starts(text), length: ns.length) {
            ns.replaceCharacters(in: NSRange(location: s.range.lowerBound, length: s.range.count), with: s.text)
        }
        return ns as String
    }

    /// All the edits as one replacement, from the first edit's start to the last one's end: one change for the text view
    /// (one undo, one notice to the server). Nil for no edits.
    public static func splice(_ edits: [TextEdit], in text: String) -> Splice? {
        let ns = text as NSString
        let all = splices(edits, starts: TextLines.starts(text), length: ns.length)
        guard let lo = all.map(\.range.lowerBound).min(), let hi = all.map(\.range.upperBound).max() else { return nil }
        let middle = NSMutableString(string: ns.substring(with: NSRange(location: lo, length: hi - lo)))
        for s in all { middle.replaceCharacters(in: NSRange(location: s.range.lowerBound - lo, length: s.range.count), with: s.text) }
        return Splice(range: lo..<hi, text: middle as String)
    }

    /// Where an offset of the old text is in the new one: shifted by the edits before it; inside a replaced range it moves
    /// to that replacement's end.
    public static func map(_ offset: Int, through splices: [Splice]) -> Int {
        var out = offset
        for s in splices {
            if s.range.upperBound <= offset, !(s.range.isEmpty && s.range.lowerBound == offset) {
                out += s.text.utf16.count - s.range.count
            } else if s.range.lowerBound < offset {
                out += s.range.lowerBound + s.text.utf16.count - offset
            }
        }
        return out
    }

    /// The UTF-16 column where the identifier ending at `column` starts (`column` itself when there is none): what a
    /// completion replaces and filters by.
    public static func wordStart(line: String, column: Int) -> Int {
        let u = Array(line.utf16)
        var i = min(column, u.count)
        while i > 0, isWord(u[i - 1]) { i -= 1 }
        return i
    }

    /// The identifier around `column` (under it or just before it), for rename's prefill.
    public static func word(line: String, column: Int) -> String {
        let u = Array(line.utf16)
        var a = min(column, u.count), b = a
        while a > 0, isWord(u[a - 1]) { a -= 1 }
        while b < u.count, isWord(u[b]) { b += 1 }
        return String(utf16CodeUnits: Array(u[a..<b]), count: b - a)
    }

    /// Letters, digits, `_`, and anything outside ASCII (an identifier's non-English letters).
    public static func isWord(_ c: UInt16) -> Bool {
        c == 95 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c >= 128
    }
}
