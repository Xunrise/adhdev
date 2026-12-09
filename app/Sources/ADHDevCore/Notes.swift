import Foundation

/// A post-it: what the user is after. Lines carry a mark (ok, open or none) and may link to a route node.
public struct Note: Decodable, Equatable, Identifiable, Sendable {
    public struct Line: Codable, Equatable, Sendable {
        public var text: String
        public var mark: String?
        public var ev: String?
        public init(text: String, mark: String? = nil, ev: String? = nil) { self.text = text; self.mark = mark; self.ev = ev }

        /// ✓ proven, ? open, · no evidence yet.
        public var glyph: String { mark == "ok" ? "✓" : mark == "open" ? "?" : "·" }
    }
    public let id: Int
    public let key: String
    public let title: String
    public let lines: [Line]
    /// Older titles, newest first.
    public let was: [String]
    public let pinned: Bool
    public let suggested: Bool
    public let away: Bool
    public let by: String
    /// The turn whose reply suggested it.
    public let turn: Int?
    public let x: Double?
    public let y: Double?

    /// Who it is from and where it stands.
    public var label: String {
        if suggested { return "Claude suggests" }
        switch (by == "claude", pinned) {
        case (true, true): return "Claude's idea, pinned by you"
        case (true, false): return "Claude's idea"
        case (false, true): return "Pinned by you"
        case (false, false): return "You"
        }
    }
}

struct NoteList: Decodable { let notes: [Note] }

/// The arguments of the `note.*` tools; unset ones are not sent.
public struct NoteArgs: Encodable, Sendable {
    public var id: Int?
    public var key: String?
    public var title: String?
    public var lines: [Note.Line]?
    public var pinned: Bool?
    public var away: Bool?
    public var x: Double?
    public var y: Double?
    public init(id: Int? = nil, key: String? = nil, title: String? = nil, lines: [Note.Line]? = nil, pinned: Bool? = nil, away: Bool? = nil,
                x: Double? = nil, y: Double? = nil) {
        self.id = id; self.key = key; self.title = title; self.lines = lines; self.pinned = pinned; self.away = away; self.x = x; self.y = y
    }
}

/// Editing a post-it in place: Return commits, an emptied line goes, an emptied title reverts.
public enum NoteEdit {
    /// The new title, or nil to keep the old one.
    public static func commitTitle(old: String, new: String) -> String? {
        let t = new.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == old ? nil : t
    }

    public enum Close: Equatable, Sendable { case commit(String), dismiss, keep }

    /// What closing a post-it does: a typed title is kept, a note with neither a draft nor a stored title is dropped.
    public static func close(draft: String, stored: String) -> Close {
        if let t = commitTitle(old: stored, new: draft) { return .commit(t) }
        return stored.isEmpty && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .dismiss : .keep
    }

    public static func commitLine(_ lines: [Note.Line], _ index: Int, _ text: String) -> [Note.Line] {
        guard lines.indices.contains(index) else { return lines }
        var out = lines
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { out.remove(at: index) } else { out[index].text = t }
        return out
    }

    public static func addLine(_ lines: [Note.Line], _ text: String) -> [Note.Line] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? lines : lines + [Note.Line(text: t)]
    }
}
