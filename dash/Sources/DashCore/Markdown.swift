import Foundation

/// A small block-level markdown parser for replies. Inline styling (bold, code spans, links) is left to
/// `AttributedString(markdown:)` in the view; this only finds the blocks, so they can be folded and tested.
public enum MD {
    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullets([String])
        case numbered([String])
        /// A fenced block. Lines are exactly as written: never trimmed, never re-indented.
        case code(lang: String?, lines: [String], isDiff: Bool)
        case quote(String)
    }

    public enum DiffLine: Equatable, Sendable { case added, removed, hunk, context }

    public static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        var bullets: [String] = []
        var numbers: [String] = []
        var quote: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))) }
            if !bullets.isEmpty { out.append(.bullets(bullets)) }
            if !numbers.isEmpty { out.append(.numbered(numbers)) }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))) }
            (para, bullets, numbers, quote) = ([], [], [], [])
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            i += 1
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3))
                let lang = t.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i])
                    i += 1
                }
                i += 1  // the closing fence; an unclosed block runs to the end
                out.append(.code(lang: lang.isEmpty ? nil : lang, lines: body, isDiff: isDiff(lang: lang, lines: body)))
            } else if t.isEmpty {
                flush()
            } else if let h = heading(t) {
                flush()
                out.append(.heading(level: h.0, text: h.1))
            } else if let b = bullet(t) {
                if bullets.isEmpty { flush() }
                bullets.append(b)
            } else if let n = number(t) {
                if numbers.isEmpty { flush() }
                numbers.append(n)
            } else if t.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(String(t.dropFirst().drop(while: { $0 == " " })))
            } else if !bullets.isEmpty || !numbers.isEmpty, line.first == " " || line.first == "\t" {
                // A wrapped list item continues the last one.
                if !bullets.isEmpty { bullets[bullets.count - 1] += " " + t } else { numbers[numbers.count - 1] += " " + t }
            } else {
                if para.isEmpty { flush() }
                para.append(t)
            }
        }
        flush()
        return out
    }

    private static func heading(_ t: String) -> (Int, String)? {
        let hashes = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), t.dropFirst(hashes).first == " " else { return nil }
        return (hashes, t.dropFirst(hashes).trimmingCharacters(in: .whitespaces))
    }

    private static func bullet(_ t: String) -> String? {
        guard let f = t.first, "-*+".contains(f), t.dropFirst().first == " " else { return nil }
        return t.dropFirst(2).trimmingCharacters(in: .whitespaces)
    }

    private static func number(_ t: String) -> String? {
        let d = t.prefix(while: \.isNumber)
        guard !d.isEmpty, d.count <= 3 else { return nil }
        let rest = t.dropFirst(d.count)
        guard let p = rest.first, ".)".contains(p), rest.dropFirst().first == " " else { return nil }
        return rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Code

    /// A `diff` or `patch` fence, or one made only of `+`, `-`, context and `@@` lines with both an addition and a
    /// removal (or a hunk header).
    public static func isDiff(lang: String, lines: [String]) -> Bool {
        if ["diff", "patch"].contains(lang.lowercased()) { return true }
        let kinds = lines.filter { !$0.isEmpty }.map(diffLine)
        if kinds.contains(.hunk) { return true }
        return kinds.contains(.added) && kinds.contains(.removed)
            && lines.allSatisfy { $0.isEmpty || ["+", "-", " ", "@", "\\"].contains($0.first!) }
    }

    public static func diffLine(_ line: String) -> DiffLine {
        if line.hasPrefix("@@") { return .hunk }
        if line.hasPrefix("+++") || line.hasPrefix("---") { return .context }
        if line.hasPrefix("+") { return .added }
        if line.hasPrefix("-") { return .removed }
        return .context
    }

    /// The first `limit` lines and how many are folded behind "show N more lines". A block one line over the limit
    /// is shown whole rather than folded behind a single line.
    public static func fold(_ lines: [String], limit: Int = Tuning.Battle.codeFoldLines) -> (shown: [String], hidden: Int) {
        lines.count > limit + 1 ? (Array(lines.prefix(limit)), lines.count - limit) : (lines, 0)
    }

    // MARK: Questions

    /// Sentences ending in "?" from paragraphs, bullets and numbered items; never from code, headings or quotes.
    /// De-duplicated, in order.
    public static func questions(_ text: String) -> [String] {
        var out: [String] = []
        for b in blocks(text) {
            switch b {
            case .paragraph(let p): out += sentences(p)
            case .bullets(let items), .numbered(let items): out += items.flatMap(sentences)
            default: break
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// The sentences of `text` (markdown stripped) that end in "?". A "?" inside a word, like a URL query, does not
    /// end one.
    private static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let chars = Array(strip(text))
        for (i, c) in chars.enumerated() {
            let next = i + 1 < chars.count ? chars[i + 1] : " "
            if c == "\n" || (".!?".contains(c) && next.isWhitespace) {
                if c == "?" { out.append(cur + "?") }
                cur = ""
            } else {
                cur.append(c)
            }
        }
        if cur.hasSuffix("?") { out.append(cur) }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count > 1 }
    }

    // MARK: Plain text and badges

    /// The text with markdown and `[[tag]]` markers removed and whitespace collapsed to single spaces: snippets and
    /// the stage teaser. Code blocks are left out.
    public static func plain(_ text: String) -> String {
        var parts: [String] = []
        for b in blocks(text) {
            switch b {
            case .heading(_, let t), .paragraph(let t), .quote(let t): parts.append(t)
            case .bullets(let items), .numbered(let items): parts += items
            case .code: break
            }
        }
        return strip(parts.joined(separator: " ")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func strip(_ s: String) -> String {
        var r = s
        r = r.replacingOccurrences(of: #"\[\[[a-z]+\]\]"#, with: "", options: .regularExpression)
        r = r.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        r = r.replacingOccurrences(of: #"(\*\*|__|~~|`|\*|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9]))"#, with: "", options: .regularExpression)
        return r
    }

    public struct Badges: Equatable, Sendable {
        public let questions: Int
        public let words: Int
        public let hasCode: Bool
    }

    /// What the teaser shows: how many questions, how many words (code excluded) and whether there is code.
    public static func badges(_ text: String) -> Badges {
        Badges(
            questions: questions(text).count,
            words: plain(text).split(whereSeparator: \.isWhitespace).count,
            hasCode: blocks(text).contains { if case .code = $0 { true } else { false } }
        )
    }
}
