import Foundation

/// What `wishlang lsp` says about one open file (`wish/fileState`): the lines Claude generated, the lines that are still a
/// prototype (mocked), the names the next cycle will generate, and the blocks with their hover. Lines are 0-based.
public struct WishState: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let item: String?
        /// wishlang's hover markdown for the block.
        public let hover: String
        public let problems: [String]
        public let untraced: Bool
    }

    public var generated: Set<Int> = []
    public var prototype: Set<Int> = []
    /// Names that will be generated, by line.
    public var pending: [Int: [String]] = [:]
    public var blocks: [Block] = []

    public init() {}

    /// Reads the untyped JSON of the reply; whatever is missing stays empty.
    public init(json: Any?) {
        guard let r = json as? [String: Any] else { return }
        func lines(_ key: String) -> Set<Int> {
            Set((r[key] as? [[String: Any]] ?? []).compactMap { ($0["start"] as? [String: Any])?["line"] as? Int })
        }
        generated = lines("generated")
        prototype = lines("prototype")
        for p in r["pending"] as? [[String: Any]] ?? [] {
            if let l = ((p["range"] as? [String: Any])?["start"] as? [String: Any])?["line"] as? Int, let n = p["name"] as? String {
                pending[l, default: []].append(n)
            }
        }
        blocks = (r["blocks"] as? [[String: Any]] ?? []).compactMap { b in
            guard let s = b["start"] as? Int, let e = b["end"] as? Int else { return nil }
            return Block(start: s, end: e, item: b["item"] as? String, hover: b["hover"] as? String ?? "",
                         problems: b["problems"] as? [String] ?? [], untraced: b["untraced"] as? Bool ?? false)
        }
    }

    public func block(at line: Int) -> Block? { blocks.first { $0.start <= line && line <= $0.end } }

    public var isEmpty: Bool { generated.isEmpty && prototype.isEmpty && pending.isEmpty }
}

/// wishlang's hover markdown, taken apart: `⚙ **generated** · cycle ok · 3 weeks ago · prototype`, the reason, the
/// edit that triggered the cycle (a fenced diff of `file: +line` entries) and the closing `git show` line.
public struct WishHover: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public let file: String
        public let added: Bool
        public let text: String
    }

    /// The first line, without markdown.
    public let head: String
    /// The reason in one line, without markdown.
    public let reason: String
    public let triggeredBy: [Change]

    public init(_ markdown: String) {
        let plain = { (s: String) in s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
        let paragraphs = markdown.components(separatedBy: "\n\n")
        head = plain((paragraphs.first ?? "").components(separatedBy: "\n").first ?? "")
        // The paragraph after the header, unless it is already the "Triggered by" part.
        let second = paragraphs.count > 1 ? paragraphs[1] : ""
        reason = second.hasPrefix("**Triggered by") ? "" : plain(second.components(separatedBy: "\n").first ?? "")
        var changes: [Change] = []
        var inDiff = false
        for l in markdown.components(separatedBy: "\n") {
            if l.hasPrefix("```diff") { inDiff = true; continue }
            if l.hasPrefix("```") { inDiff = false; continue }
            guard inDiff, let r = l.range(of: ": +") ?? l.range(of: ": -") else { continue }
            let sign = l[l.index(r.lowerBound, offsetBy: 2)]
            changes.append(Change(file: String(l[..<r.lowerBound]), added: sign == "+", text: String(l[r.upperBound...])))
        }
        triggeredBy = changes
    }
}

/// The journal's last cycle, when Claude made it (the daemon's `wish.last_cycle`).
public struct WishCycle: Equatable, Sendable {
    public struct Trigger: Equatable, Sendable {
        public let file: String
        public let text: String
    }

    public struct Reply: Decodable, Sendable {
        public let cycle: Bool?
        public let sha: String?
        public let message: String?
        public let files: [String]?
        public let lines: [Int]?
    }

    public let sha: String
    /// The subject, without `cycle ok: `.
    public let title: String
    /// What Claude did, in full: the message's paragraph after the subject.
    public let summary: String
    /// Your lines that triggered it, from the `Triggered-by:` trailer: only added lines, and only lines with a letter in
    /// them (a bare `}` would point at every closing bracket).
    public let triggers: [Trigger]
    public let files: Set<String>
    /// The lines of the open buffer the cycle wrote.
    public let lines: Set<Int>

    public init?(_ reply: Reply) {
        guard reply.cycle == true, let sha = reply.sha, let message = reply.message else { return nil }
        self.sha = sha
        let subject = message.components(separatedBy: "\n").first ?? ""
        title = subject.hasPrefix("cycle ok: ") ? String(subject.dropFirst(10)) : subject
        let paragraphs = message.components(separatedBy: "\n\n")
        summary = paragraphs.count > 1 ? paragraphs[1] : subject
        var found: [Trigger] = []
        var inTrigger = false
        for l in message.components(separatedBy: "\n") {
            if l.hasPrefix("Triggered-by:") { inTrigger = true; continue }
            guard inTrigger else { continue }
            if l.isEmpty || (l.hasSuffix(":") && !l.contains(": ")) { inTrigger = false; continue }
            if let r = l.range(of: ": +") {
                let text = String(l[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if text.contains(where: \.isLetter) { found.append(Trigger(file: String(l[..<r.lowerBound]), text: text)) }
            }
        }
        triggers = found
        files = Set(reply.files ?? [])
        lines = Set(reply.lines ?? [])
    }
}

/// One quiet mark per line of the gutter.
public enum WishMark: Equatable, Sendable {
    /// Nothing: yours.
    case yours
    /// Faint blue: generated.
    case generated
    /// Solid blue: generated by the last cycle.
    case fresh
    /// Amber: still a prototype.
    case prototype
    /// Amber dot: your line that triggered the last cycle.
    case trigger
}

/// The open file seen through wishlang: marks, the why at the cursor, the details of a block.
public struct WishFile: Sendable {
    public let state: WishState
    public let cycle: WishCycle?
    public let path: String
    public let lines: [String]

    /// Your lines in this file that triggered the last cycle: the first line whose trimmed text is the trigger's.
    public let triggerLines: Set<Int>

    public init(state: WishState, cycle: WishCycle?, path: String, lines: [String]) {
        self.state = state
        self.cycle = cycle
        self.path = path
        self.lines = lines
        let mine = cycle?.triggers.filter { $0.file == path } ?? []
        if mine.isEmpty {
            triggerLines = []
        } else {
            let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
            triggerLines = Set(mine.compactMap { t in trimmed.firstIndex(of: t.text) })
        }
    }

    public func mark(_ line: Int) -> WishMark {
        if state.prototype.contains(line) { return .prototype }
        if state.generated.contains(line) { return cycle?.lines.contains(line) == true ? .fresh : .generated }
        return triggerLines.contains(line) ? .trigger : .yours
    }

    /// The first line of the block a line belongs to, or of the trigger line itself: where its note sits.
    public func anchor(of line: Int) -> Int {
        if triggerLines.contains(line) { return line }
        return state.block(at: line)?.start ?? line
    }

    /// `✦ Name, Other` for names the next cycle will generate on this line.
    public func pendingText(_ line: Int) -> String? {
        state.pending[line].map { "✦ " + $0.joined(separator: ", ") }
    }

    /// What the cursor line says about itself, in place of the blame line. Nil on a line with names still to generate.
    public func why(_ line: Int) -> String? {
        guard state.pending[line] == nil else { return nil }
        let because = cycle?.triggers.first.map { "because of “\($0.text.prefix(40))”" }
        switch mark(line) {
        case .trigger: return "✎ yours · triggered the last cycle"
        case .fresh: return "⚙ last cycle · " + (because ?? cycle?.title ?? "")
        case .generated, .prototype:
            if let b = state.block(at: line), !WishHover(b.hover).head.isEmpty { return WishHover(b.hover).head }
            return mark(line) == .prototype ? "⚙ prototype" : "⚙ generated"
        case .yours: return "✎ yours"
        }
    }

    /// The note for the block a line is in, as inline markdown: wishlang's own account of a generated block (its hover, with the
    /// edit that caused it), or the cause and effect of the last cycle on your line that triggered it, or just "yours".
    /// SwiftUI's markdown is inline only, so fenced diff lines become code spans of their own.
    public func detail(_ line: Int, unsaved: Bool = false) -> String {
        let file = (path as NSString).lastPathComponent
        var out: [String] = []
        if triggerLines.contains(line), let c = cycle {
            out.append("✎ **Yours**, and it triggered the last cycle")
            out.append(c.summary)
            let changed = c.files.filter { !$0.hasPrefix(".wish") }.sorted()
            if !changed.isEmpty { out.append("Claude changed " + changed.map { "`\($0)`" }.joined(separator: ", ")) }
        } else if let b = state.block(at: line), state.generated.contains(line) || state.prototype.contains(line) {
            let hover = b.hover.components(separatedBy: "\n").filter { !$0.hasPrefix("```") }.map { l -> String in
                // "src/browser.rs: +        Self {" becomes "+ Self {", the file kept only when it is another one.
                guard let r = l.range(of: ": +") ?? l.range(of: ": -") else { return l }
                let f = String(l[..<r.lowerBound]), sign = l[l.index(r.lowerBound, offsetBy: 2)]
                let code = l[r.upperBound...].trimmingCharacters(in: .whitespaces)
                return (f == path ? "" : "\((f as NSString).lastPathComponent) ") + "`\(sign) \(code)`"
            }.joined(separator: "\n")
            out.append(hover.isEmpty ? "⚙ **Generated**" : hover)
            if state.prototype.contains(line) { out.append("**Prototype:** still mocked; `wishlang implement` makes it real.") }
            out.append("\(file) · lines \(b.start + 1)–\(b.end + 1)")
        } else {
            out.append("✎ **Yours**" + (unsaved ? ", not saved yet" : ""))
            if let p = state.pending[line] { out.append("✦ The next cycle will generate " + p.map { "`\($0)`" }.joined(separator: ", ")) }
        }
        return out.joined(separator: "\n\n")
    }

    /// The minimap edge of an item: amber if any of it is still a prototype, blue if Claude wrote most of it, none if yours.
    public func edge(from start: Int, to end: Int) -> WishEdge {
        let range = start...max(start, end)
        if range.contains(where: state.prototype.contains) { return .prototype }
        let code = range.filter { $0 < lines.count && !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        let generated = code.filter { state.generated.contains($0) }.count
        return generated * 2 > code.count ? .generated : .yours
    }
}

public enum WishEdge: Equatable, Sendable { case yours, generated, prototype }
