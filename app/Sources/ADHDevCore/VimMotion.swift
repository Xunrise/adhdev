import Foundation

/// Where vim's motions and searches land, as text and offsets in, offset out. Offsets are UTF-16 like `TextLines`.
/// The caret never rests on a line's newline: a line's last column is its last character.
public enum VimMotion {
    public struct Result: Equatable, Sendable {
        public var offset: Int
        /// The column to keep through consecutive j/k; nil after any other motion.
        public var goal: Int?
    }

    /// `stops` are the lines `{` and `}` go to instead of the top-level items (a wishlang view's, see `WishFile.stops`); past the
    /// first or last one they stay put.
    public static func apply(_ motion: Vim.Motion, count: Int, in text: String, from offset: Int, goal: Int? = nil, stops: [Int]? = nil) -> Result {
        let ns = text as NSString
        let at = min(max(offset, 0), ns.length)
        let count = max(count, 1)
        switch motion {
        case .left:
            var o = at
            for _ in 0..<count where o > lineStart(ns, o) { o = ns.rangeOfComposedCharacterSequence(at: o - 1).location }
            return Result(offset: o, goal: nil)
        case .right:
            var o = at
            for _ in 0..<count {
                let next = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: min(o, max(ns.length - 1, 0))))
                guard next <= lastColumn(ns, o) else { break }
                o = next
            }
            return Result(offset: o, goal: nil)
        case .down, .up:
            let starts = TextLines.starts(text)
            let lastLine = realLastLine(ns, starts)
            let line = TextLines.line(containing: at, starts: starts)
            let column = goal ?? at - starts[line]
            let target = min(max(line + (motion == .down ? count : -count), 0), lastLine)
            let start = starts[target]
            return Result(offset: min(start + column, lastColumn(ns, start)), goal: column)
        case .wordForward: return Result(offset: wordForward(ns, at, count), goal: nil)
        case .wordBack: return Result(offset: wordBack(ns, at, count), goal: nil)
        case .lineStart: return Result(offset: lineStart(ns, at), goal: nil)
        case .firstNonBlank: return Result(offset: firstNonBlank(ns, at), goal: nil)
        case .lineEnd: return Result(offset: lastColumn(ns, at), goal: nil)
        case .line(let n):
            let starts = TextLines.starts(text)
            return Result(offset: firstNonBlank(ns, starts[min(max(n - 1, 0), realLastLine(ns, starts))]), goal: nil)
        case .lastLine:
            let starts = TextLines.starts(text)
            return Result(offset: firstNonBlank(ns, starts[realLastLine(ns, starts)]), goal: nil)
        case .itemNext, .itemPrev:
            let starts = TextLines.starts(text)
            let line = TextLines.line(containing: at, starts: starts)
            if let stops {
                // A view's stops: at the last one, `}` stays put.
                var at = line
                for _ in 0..<count { at = Stops.next(from: at, in: stops, forward: motion == .itemNext) ?? at }
                return Result(offset: starts[at], goal: nil)
            }
            let items = itemStarts(text)
            let target: Int
            if motion == .itemNext {
                let ahead = items.filter { $0 > line }
                target = ahead.count >= count ? ahead[count - 1] : realLastLine(ns, starts)
            } else {
                let behind = items.filter { $0 < line }
                target = behind.count >= count ? behind[behind.count - count] : 0
            }
            return Result(offset: starts[target], goal: nil)
        }
    }

    // MARK: Lines

    private static func lineStart(_ ns: NSString, _ offset: Int) -> Int { ns.lineRange(for: NSRange(location: offset, length: 0)).location }

    /// The last character of the line holding `offset`, or its start when the line is empty.
    private static func lastColumn(_ ns: NSString, _ offset: Int) -> Int {
        var start = 0, end = 0, contents = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: offset, length: 0))
        return contents > start ? ns.rangeOfComposedCharacterSequence(at: contents - 1).location : start
    }

    private static func firstNonBlank(_ ns: NSString, _ offset: Int) -> Int {
        var start = 0, end = 0, contents = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: offset, length: 0))
        var o = start
        while o < contents, [32, 9].contains(ns.character(at: o)) { o += 1 }
        return o < contents ? o : lastColumn(ns, start)
    }

    /// The last line that has text; the empty line after a closing newline does not count.
    private static func realLastLine(_ ns: NSString, _ starts: [Int]) -> Int {
        starts.count > 1 && starts[starts.count - 1] == ns.length ? starts.count - 2 : starts.count - 1
    }

    // MARK: Words

    /// 0 blank, 1 word, 2 punctuation. Surrogates count as word characters.
    private static func cls(_ c: unichar) -> Int {
        if c == 32 || c == 9 || c == 10 || c == 13 { return 0 }
        if c == 95 || (0xD800...0xDFFF).contains(c) { return 1 }
        guard let s = Unicode.Scalar(c) else { return 1 }
        return CharacterSet.alphanumerics.contains(s) ? 1 : 2
    }

    private static func wordForward(_ ns: NSString, _ from: Int, _ count: Int) -> Int {
        let n = ns.length
        var i = from
        for _ in 0..<count {
            guard i < n else { break }
            let start = i
            let c = cls(ns.character(at: i))
            if c != 0 { while i < n, cls(ns.character(at: i)) == c { i += 1 } }
            // An empty line is a word of its own.
            while i < n, cls(ns.character(at: i)) == 0 {
                if i > start, ns.character(at: i) == 10, ns.character(at: i - 1) == 10 { break }
                i += 1
            }
        }
        return min(i, lastOffset(ns))
    }

    private static func wordBack(_ ns: NSString, _ from: Int, _ count: Int) -> Int {
        var i = from
        for _ in 0..<count {
            guard i > 0 else { break }
            i -= 1
            while i > 0, cls(ns.character(at: i)) == 0 {
                if ns.character(at: i) == 10, ns.character(at: i - 1) == 10 { break }
                i -= 1
            }
            let c = cls(ns.character(at: i))
            while i > 0, c != 0, cls(ns.character(at: i - 1)) == c { i -= 1 }
        }
        return i
    }

    /// The last offset the caret can rest on in the whole text.
    private static func lastOffset(_ ns: NSString) -> Int {
        let n = ns.length
        guard n > 0 else { return 0 }
        return ns.character(at: n - 1) == 10 && n >= 2 && ns.character(at: n - 2) != 10 ? n - 2 : n - 1
    }

    // MARK: Items

    /// 0-based lines where a top-level item starts: a line at column 0 that is not a closing bracket, with the
    /// comments (but not `//!`) and attributes right above it counted as part of the item. Blank lines end such a run.
    public static func itemStarts(_ text: String) -> [Int] {
        var out: [Int] = []
        var attached = false
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard let f = line.first, f != " ", f != "\t", !")]}".contains(f) else { attached = false; continue }
            let lead = (line.hasPrefix("//") && !line.hasPrefix("//!")) || line.hasPrefix("#[") || line.hasPrefix("@")
            if !attached { out.append(i) }
            attached = lead
        }
        return out
    }

    // MARK: Search

    /// The next match of `pattern` after `offset` (before it, backwards), wrapping round. A literal search, case
    /// insensitive unless the pattern has a capital.
    public static func search(_ pattern: String, in text: String, from offset: Int, forward: Bool) -> Int? {
        guard !pattern.isEmpty else { return nil }
        let ns = text as NSString
        let options: NSString.CompareOptions = pattern == pattern.lowercased() ? [.caseInsensitive] : []
        let at = min(max(offset, 0), ns.length)
        if forward {
            let after = min(at + 1, ns.length)
            let hit = ns.range(of: pattern, options: options, range: NSRange(location: after, length: ns.length - after))
            if hit.location != NSNotFound { return hit.location }
            let wrap = ns.range(of: pattern, options: options, range: NSRange(location: 0, length: min(at + pattern.utf16.count, ns.length)))
            return wrap.location == NSNotFound ? nil : wrap.location
        }
        let hit = ns.range(of: pattern, options: options.union(.backwards), range: NSRange(location: 0, length: at))
        if hit.location != NSNotFound { return hit.location }
        let wrap = ns.range(of: pattern, options: options.union(.backwards), range: NSRange(location: at, length: ns.length - at))
        return wrap.location == NSNotFound ? nil : wrap.location
    }

    // MARK: Scrolling

    /// Lines ⌃d/⌃u or ⌃f/⌃b move, for a viewport of `rows` lines.
    public static func scrollLines(_ kind: Vim.Scroll, rows: Int, count: Int) -> Int {
        let step = switch kind {
        case .halfDown, .halfUp: max(rows / 2, 1)
        case .pageDown, .pageUp: max(rows - Tuning.Vim.pageOverlap, 1)
        }
        return (kind == .halfDown || kind == .pageDown ? 1 : -1) * step * max(count, 1)
    }
}
