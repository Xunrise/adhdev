import Foundation

// MARK: - Wire models

/// One stored turn of a ticket's Claude session (`GET /api/acp/:key/thread`). `reply` is the raw streamed text,
/// whitespace intact; tool `offset`s are UTF-8 bytes into it.
public struct Turn: Decodable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let session: String?
    /// `seed` only when the app sent the opening prompt itself; a user-supplied first prompt is `user`.
    public let kind: String
    public let started: String
    public let ended: String?
    public let prompt: String
    public let reply: String
    public let tools: [ToolCall]
    public let stopReason: String?
    public let error: String?
    /// The round the turn was fought in, if any.
    public let round: Int?
    /// What the user sees for this turn, apart from the text Claude got: the prompt they typed, or the ticket body for a seed.
    public let shown: String?

    public var isSeed: Bool { kind == "seed" }
}

/// A page of turns, newest first; `more` says older ones exist.
public struct ThreadPage: Decodable, Equatable, Sendable {
    public let turns: [Turn]
    public let more: Bool
    public init(turns: [Turn], more: Bool) { (self.turns, self.more) = (turns, more) }
}

// MARK: - Reply tags

/// The `[[say]]`, `[[ask]]`, `[[status]]` ... line prefixes of a reply (see `src/acp/view.rs`).
public enum ReplyTags {
    public struct Piece: Equatable, Sendable {
        public let kind: String
        public let text: String
    }

    static let tags = ["say", "status", "ask", "warn", "error", "quest", "adventure"]

    /// Splits a reply into pieces by its tag lines. Untagged text continues the previous piece (`say` at the start).
    /// Unlike the daemon's own segmenter, whitespace is kept: indentation and interior blank lines survive, only
    /// blank lines at a piece's edges go. `[[status]]` pieces are dropped.
    public static func split(_ reply: String, startingKind: String = "say") -> [Piece] {
        var out: [(kind: String, lines: [Substring])] = []
        var kind = startingKind
        var open = false
        for line in reply.split(separator: "\n", omittingEmptySubsequences: false) {
            let head = line.drop(while: { $0 == " " || $0 == "\t" })
            if let t = tags.first(where: { head.hasPrefix("[[\($0)]]") }) {
                kind = t
                let rest = head.dropFirst(t.count + 4)
                out.append((t, [rest.first == " " ? rest.dropFirst() : rest]))
                open = true
            } else if open {
                out[out.count - 1].lines.append(line)
            } else {
                out.append((kind, [line]))
                open = true
            }
        }
        return out.compactMap { seg in
            var lines = seg.lines
            while let f = lines.first, f.allSatisfy(\.isWhitespace) { lines.removeFirst() }
            while let l = lines.last, l.allSatisfy(\.isWhitespace) { lines.removeLast() }
            var text = lines.joined(separator: "\n")
            while let l = text.last, l.isWhitespace { text.removeLast() }
            return text.isEmpty || seg.kind == "status" ? nil : Piece(kind: seg.kind, text: text)
        }
    }

    /// The tag kind the text ends in (`say` when it has none): carries a piece across a tool call.
    static func endKind(_ reply: String, startingKind: String = "say") -> String {
        var kind = startingKind
        for line in reply.split(separator: "\n", omittingEmptySubsequences: false) {
            let head = line.drop(while: { $0 == " " || $0 == "\t" })
            if let t = tags.first(where: { head.hasPrefix("[[\($0)]]") }) { kind = t }
        }
        return kind
    }
}

// MARK: - Messages

public struct ThreadMessage: Equatable, Identifiable, Sendable {
    public enum Role: Equatable, Sendable {
        /// What you typed.
        case you
        /// The app's opening prompt: the ticket text it sent.
        case briefing
        case claude
    }
    public enum Block: Equatable, Sendable {
        case text(String)
        /// An `[[ask]]` segment: a question Claude needs answered.
        case ask(String)
        /// A `[[warn]]`, `[[error]]`, `[[quest]]` or `[[adventure]]` segment, or a turn's error.
        case note(kind: String, text: String)
        /// A run of consecutive tool calls: how many, and their titles.
        case tools(Int, [String])
    }

    public let id: String
    public let role: Role
    public let blocks: [Block]
    public let turn: Int?
    public let round: Int?
    public let at: String?
    /// Still streaming: built from the live session view, not a stored turn.
    public let live: Bool
    /// A briefing's user-facing text (`Turn.shown`), what Clean shows in its place.
    public var shown: String? = nil

    /// The reply's markdown, `[[tag]]`-free: its text blocks, joined.
    public var text: String {
        blocks.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined(separator: "\n\n")
    }

    /// Questions to put in the "asks you" box: `[[ask]]` segments and the "?" sentences of the text, de-duplicated.
    public var questions: [String] {
        var out: [String] = []
        for b in blocks {
            switch b {
            case .ask(let t): out.append(t)
            case .text(let t): out += MD.questions(t)
            default: break
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Everything readable, for search and copy.
    public var plainText: String {
        blocks.map {
            switch $0 {
            case .text(let t), .ask(let t), .note(_, let t): t
            case .tools(let n, let titles): "\(n) tool call\(n == 1 ? "" : "s"): " + titles.joined(separator: ", ")
            }
        }.joined(separator: "\n\n")
    }
}

public enum Conversation {
    /// Claude's side of a turn: the reply split at its tool calls, tags stripped, runs of tools folded.
    public static func message(from turn: Turn) -> ThreadMessage {
        var blocks = blocks(reply: turn.reply, tools: turn.tools)
        if let e = turn.error, !e.isEmpty { blocks.append(.note(kind: "error", text: e)) }
        return ThreadMessage(id: "t\(turn.id)", role: .claude, blocks: blocks, turn: turn.id, round: turn.round, at: turn.ended ?? turn.started, live: false)
    }

    /// The prompt of a stored turn: the full briefing for a seed (its `shown` text rides along for Clean), otherwise
    /// what you saw: `shown`, else what you typed.
    public static func prompt(of turn: Turn) -> ThreadMessage? {
        let shown = turn.shown?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let p = (turn.isSeed ? turn.prompt : shown ?? turn.prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return nil }
        return ThreadMessage(id: "p\(turn.id)", role: turn.isSeed ? .briefing : .you, blocks: [.text(p)], turn: turn.id, round: turn.round, at: turn.started, live: false, shown: turn.isSeed ? shown : nil)
    }

    /// The thread, oldest first: each stored turn as prompt and reply, then the live turn while it is working or
    /// needs you. Once the turn ends it is stored, so a finished turn is never shown twice.
    public static func assemble(stored: [Turn], live: SessionView?) -> [ThreadMessage] {
        var out: [ThreadMessage] = []
        for t in stored.sorted(by: { $0.id < $1.id }) {
            if let p = prompt(of: t) { out.append(p) }
            let m = message(from: t)
            if !m.blocks.isEmpty { out.append(m) }
        }
        guard let v = live, v.state == .working || v.state == .needs else { return out }
        // The live view carries no prompt of its own; the newest `user` log line is it.
        if let line = v.log.last(where: { $0.role == "user" }),
           let p = line.text?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            let seed = line.seed == true
            let shown = seed ? line.shown?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty : nil
            out.append(ThreadMessage(id: "live-prompt", role: seed ? .briefing : .you, blocks: [.text(p)], turn: nil, round: nil, at: nil, live: true, shown: shown))
        }
        let b = blocks(reply: v.message ?? "", tools: v.tools)
        if !b.isEmpty {
            out.append(ThreadMessage(id: "live", role: .claude, blocks: b, turn: nil, round: nil, at: nil, live: true))
        }
        return out
    }

    /// Splits `reply` on the tools' UTF-8 byte offsets (never on characters) and folds consecutive tools.
    static func blocks(reply: String, tools: [ToolCall]) -> [ThreadMessage.Block] {
        let bytes = Array(reply.utf8)
        // A tool without an offset (older daemon) goes to the end; a mid-character offset snaps back to its start.
        let cuts = tools.enumerated().map { i, t -> (at: Int, tool: ToolCall, i: Int) in
            var at = min(max(t.offset ?? bytes.count, 0), bytes.count)
            while at > 0, at < bytes.count, bytes[at] & 0xC0 == 0x80 { at -= 1 }
            return (at, t, i)
        }.sorted { ($0.at, $0.i) < ($1.at, $1.i) }

        var out: [ThreadMessage.Block] = []
        var pending: [String] = []
        func flushTools() {
            if !pending.isEmpty { out.append(.tools(pending.count, pending)) }
            pending = []
        }
        var kind = "say"
        func text(_ chunk: ArraySlice<UInt8>) {
            let s = String(decoding: chunk, as: UTF8.self)
            let pieces = ReplyTags.split(s, startingKind: kind)
            kind = ReplyTags.endKind(s, startingKind: kind)
            guard !pieces.isEmpty else { return }
            flushTools()
            for p in pieces {
                switch p.kind {
                case "say": out.append(.text(p.text))
                case "ask": out.append(.ask(p.text))
                default: out.append(.note(kind: p.kind, text: p.text))
                }
            }
        }
        var from = 0
        for c in cuts {
            text(bytes[from..<c.at])
            from = c.at
            pending.append(c.tool.title ?? c.tool.kind ?? "tool")
        }
        text(bytes[from...])
        flushTools()
        return out
    }
}

// MARK: - Clean view

public enum ThreadClean {
    /// The thread without the machinery: a briefing becomes your message holding only what you saw (dropped when it
    /// has none, and it asks nothing); tool runs and `warn` notes go; messages left empty go. Verbose is the input.
    public static func messages(_ all: [ThreadMessage]) -> [ThreadMessage] {
        all.compactMap { m in
            var m = m
            if m.role == .briefing {
                guard let s = m.shown, !s.isEmpty else { return nil }
                return ThreadMessage(id: m.id, role: .you, blocks: [.text(s)], turn: m.turn, round: m.round, at: m.at, live: m.live)
            }
            let blocks: [ThreadMessage.Block] = m.blocks.filter {
                switch $0 {
                case .tools: false
                case .note(let kind, _): kind != "warn"
                default: true
                }
            }.compactMap {
                guard m.role == .claude, case .text(let t) = $0 else { return $0 }
                let s = ChangesBlock.strip(t)
                return s.isEmpty ? nil : .text(s)
            }
            guard !blocks.isEmpty else { return nil }
            m = ThreadMessage(id: m.id, role: m.role, blocks: blocks, turn: m.turn, round: m.round, at: m.at, live: m.live)
            return m
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - History list

public enum ThreadHistory {
    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: Int
        public let started: String
        /// The reply's first words, markdown stripped.
        public let snippet: String
        public let questions: Int
    }
    public struct Group: Equatable, Identifiable, Sendable {
        /// Local `YYYY-MM-DD`.
        public let day: String
        public let round: Int?
        public let entries: [Entry]
        public var id: String { "\(day)#\(round.map(String.init) ?? "-")" }
    }

    public static let snippetLength = 90

    /// Turns grouped by local day and round (consecutive turns of the same day and round share a group), newest
    /// first. Turns with an unreadable timestamp land on the day of the previous one, or "".
    public static func groups(_ turns: [Turn], calendar: Calendar = .current) -> [Group] {
        var out: [Group] = []
        var lastDay = ""
        for t in turns.sorted(by: { $0.id > $1.id }) {
            if let d = Formatting.timestamp(t.started) {
                let c = calendar.dateComponents([.year, .month, .day], from: d)
                lastDay = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            }
            let m = message(t)
            let entry = Entry(id: t.id, started: t.started, snippet: String(MD.plain(m.text).prefix(snippetLength)), questions: m.questions.count)
            if let g = out.last, g.day == lastDay, g.round == t.round {
                out[out.count - 1] = Group(day: g.day, round: g.round, entries: g.entries + [entry])
            } else {
                out.append(Group(day: lastDay, round: t.round, entries: [entry]))
            }
        }
        return out
    }

    private static func message(_ t: Turn) -> ThreadMessage { Conversation.message(from: t) }
}

// MARK: - Answering and quoting

public enum Answering {
    /// What is sent when you answer a question: the question quoted, then your reply.
    public static func compose(question: String, reply: String) -> String {
        let q = Quote.quoted(question)
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.isEmpty ? q : q + "\n\n" + r
    }
}

public enum Quote {
    /// `> text` for each line.
    static func quoted(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
    }

    /// The draft with `text` quoted in front of it and a blank line between, ready to type under.
    public static func insert(_ text: String, into draft: String) -> String {
        quoted(text) + "\n\n" + draft
    }
}

// MARK: - Paging, search, day labels

public enum ThreadPaging {
    /// `page` (newest first, as the daemon sends it) merged into `turns` (oldest first): de-duplicated by id, so a
    /// reload after a new turn and an older page can both land without doubling anything.
    public static func merge(_ turns: [Turn], with page: [Turn]) -> [Turn] {
        var byID: [Int: Turn] = [:]
        for t in turns + page { byID[t.id] = t }
        return byID.values.sorted { $0.id < $1.id }
    }
}

public enum ThreadSearch {
    /// Whether `message` contains `query`, ignoring case and diacritics. A blank query matches everything.
    public static func matches(_ message: ThreadMessage, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || message.plainText.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

extension ThreadHistory {
    /// "Today", "Yesterday" or the day itself, for a group header; `day` and `today` are local `YYYY-MM-DD`.
    public static func dayLabel(_ day: String, today: String, calendar: Calendar = .current) -> String {
        if day == today { return "Today" }
        let f = DateFormatter()
        f.calendar = calendar
        f.dateFormat = "yyyy-MM-dd"
        if let t = f.date(from: today), let y = calendar.date(byAdding: .day, value: -1, to: t), f.string(from: y) == day { return "Yesterday" }
        return day.isEmpty ? "Earlier" : day
    }
}
