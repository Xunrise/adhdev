import Foundation

/// Offsets are UTF-16, as in NSString and the language server protocol; lines and characters are 0-based.
public enum TextLines {
    /// The offset each line starts at; the last entry is the (possibly empty) line after the final newline.
    public static func starts(_ text: String) -> [Int] {
        var out = [0]
        var offset = 0
        for u in text.utf16 {
            offset += 1
            if u == 10 { out.append(offset) }
        }
        return out
    }

    /// The lines a mouse drag covered, as visual line mode takes them: the line the drag began on (`start`, an offset)
    /// and the line it ended on. `selection` is the text it selected, as offsets; a selection that ends at the very
    /// start of a line does not include that line.
    public static func dragged(selection: Range<Int>, from start: Int, starts: [Int]) -> (anchor: Int, caret: Int) {
        let first = line(containing: selection.lowerBound, starts: starts)
        let last = line(containing: max(selection.lowerBound, selection.upperBound - 1), starts: starts)
        let anchor = line(containing: start, starts: starts)
        return (anchor, anchor == first ? last : first)
    }

    /// The line an offset is on, by binary search; `starts` is never empty.
    public static func line(containing offset: Int, starts: [Int]) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    public static func position(of offset: Int, starts: [Int]) -> (line: Int, character: Int) {
        let line = line(containing: offset, starts: starts)
        return (line, offset - starts[line])
    }

    /// Clamped to the text, so a stale position from a server can't point outside it.
    public static func offset(line: Int, character: Int, starts: [Int], length: Int) -> Int {
        guard line >= 0 else { return 0 }
        guard line < starts.count else { return length }
        return min(starts[line] + max(0, character), length)
    }
}

/// The classic editor's key behaviour, as text in and text out.
public enum EditActions {
    public static let indent = "    "

    /// What Enter inserts at the end of `lineBeforeCaret`: a newline, the line's indent, one level deeper after `{`, `(` or `[`.
    public static func newline(after lineBeforeCaret: String) -> String {
        let lead = String(lineBeforeCaret.prefix { $0 == " " || $0 == "\t" })
        let opens = lineBeforeCaret.last { !$0.isWhitespace }.map { "{([".contains($0) } ?? false
        return "\n" + lead + (opens ? indent : "")
    }

    /// ⇧Tab: one level of indent off the line, or what spaces there are when it is indented less.
    public static func outdent(_ line: String) -> String {
        line.hasPrefix(indent) ? String(line.dropFirst(indent.count)) : String(line.drop { $0 == " " })
    }

    /// ⌘/: comments the lines out, or, when every non-blank line is already commented, uncomments them.
    public static func toggleComment(_ lines: [String]) -> [String] {
        let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let uncomment = !code.isEmpty && code.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        return lines.map { l in
            guard !l.trimmingCharacters(in: .whitespaces).isEmpty else { return l }
            let lead = String(l.prefix { $0 == " " || $0 == "\t" })
            let rest = l.dropFirst(lead.count)
            if uncomment { return lead + (rest.hasPrefix("// ") ? String(rest.dropFirst(3)) : String(rest.dropFirst(2))) }
            return lead + "// " + rest
        }
    }

    /// The bracket next to the caret (before it first) and its partner, as offsets; nil when there is none or it is unmatched.
    /// Brackets inside strings and comments are counted like any other.
    public static func bracketPair(in text: String, caret: Int) -> (Int, Int)? {
        let u = Array(text.utf16)
        let pairs: [UInt16: (UInt16, Int)] = [40: (41, 1), 91: (93, 1), 123: (125, 1), 41: (40, -1), 93: (91, -1), 125: (123, -1)]
        for at in [caret - 1, caret] where at >= 0 && at < u.count {
            guard let (partner, step) = pairs[u[at]] else { continue }
            var depth = 0, i = at
            while i >= 0 && i < u.count {
                if u[i] == u[at] { depth += 1 } else if u[i] == partner { depth -= 1; if depth == 0 { return (at, i) } }
                i += step
            }
            return nil
        }
        return nil
    }
}

/// Test functions, for the gutter's ▶ and for ⌘R.
public enum TestFunctions {
    /// 1-based line of each test function's `fn` (Rust: after `#[test]`) or method (Java: after `@Test`), with its name.
    public static func find(in text: String) -> [Int: String] {
        let lines = text.components(separatedBy: "\n")
        var out: [Int: String] = [:]
        var armed = false
        for (i, l) in lines.enumerated() {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t == "#[test]" || t == "@Test" || t.hasPrefix("@Test(") { armed = true; continue }
            if t.hasPrefix("#[") || t.hasPrefix("@") || t.isEmpty || t.hasPrefix("//") { continue }
            if armed, let name = functionName(t) { out[i + 1] = name }
            armed = false
        }
        return out
    }

    /// The test the caret is in: the nearest test function at or above `line` (1-based).
    public static func name(at line: Int, in text: String) -> String? {
        find(in: text).filter { $0.key <= line }.max { $0.key < $1.key }?.value
    }

    private static func functionName(_ t: String) -> String? {
        if let r = t.range(of: "fn ") {
            return String(t[r.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" })
        }
        // A Java method: the identifier before the first "(".
        guard let paren = t.firstIndex(of: "(") else { return nil }
        return t[..<paren].split(separator: " ").last.map(String.init)
    }
}

/// Which language server may see a file: only the one for its own language.
public enum LanguageServers {
    public static func languageID(for path: String) -> String? {
        (path as NSString).pathExtension == "rs" ? "rust" : nil
    }
}

/// rust-analyzer's semantic tokens, mapped onto the highlight kinds the skin colours.
public enum SemanticTokens {
    /// `data` is the LSP flat array of (deltaLine, deltaStart, length, type, modifiers) groups.
    public static func decode(_ data: [Int], legend: [String], text: String) -> [Syntax.Highlight] {
        let starts = TextLines.starts(text)
        let length = text.utf16.count
        var out: [Syntax.Highlight] = []
        var line = 0, char = 0, i = 0
        while i + 4 < data.count {
            line += data[i]
            char = data[i] == 0 ? char + data[i + 1] : data[i + 1]
            let len = data[i + 2], type = data[i + 3]
            i += 5
            guard line < starts.count, type < legend.count, let kind = kind(legend[type]) else { continue }
            let start = starts[line] + char
            if start + len <= length { out.append(Syntax.Highlight(range: NSRange(location: start, length: len), kind: kind)) }
        }
        return out
    }

    public static func kind(_ type: String) -> Syntax.TokenKind? {
        switch type {
        case "keyword", "selfKeyword", "boolean": .keyword
        case "function", "method": .function
        case "struct", "enum", "type", "class", "interface", "typeParameter", "builtinType", "enumMember": .type
        case "string", "escapeSequence", "formatSpecifier": .string
        case "number": .number
        case "comment": .comment
        case "macro": .macro
        case "attribute", "derive", "decorator": .attribute
        case "namespace", "lifetime": .lifetime
        default: nil
        }
    }
}

/// The workspace's files as a tree, flattened to the rows that are showing.
public enum FileTree {
    public struct Node: Equatable, Sendable {
        public let name: String
        /// Path from the repo root; for a directory, without a trailing slash.
        public let path: String
        public let isDirectory: Bool
        public var children: [Node]
    }

    public struct Row: Equatable, Sendable {
        public let node: Node
        public let depth: Int
    }

    /// Directories first, then files, each alphabetical.
    public static func build(_ paths: [String]) -> [Node] {
        func level(_ paths: [[Substring]], prefix: String) -> [Node] {
            var dirs: [Substring: [[Substring]]] = [:]
            var files: [Node] = []
            for p in paths {
                if p.count == 1 { files.append(Node(name: String(p[0]), path: prefix + p[0], isDirectory: false, children: [])) }
                else { dirs[p[0], default: []].append(Array(p.dropFirst())) }
            }
            let folders = dirs.keys.sorted().map { d in
                Node(name: String(d), path: prefix + d, isDirectory: true, children: level(dirs[d]!, prefix: prefix + d + "/"))
            }
            return folders + files.sorted { $0.name < $1.name }
        }
        return level(paths.map { $0.split(separator: "/") }, prefix: "")
    }

    public static func rows(_ nodes: [Node], expanded: Set<String>, depth: Int = 0) -> [Row] {
        nodes.flatMap { n in
            [Row(node: n, depth: depth)] + (n.isDirectory && expanded.contains(n.path) ? rows(n.children, expanded: expanded, depth: depth + 1) : [])
        }
    }

    /// The directories above a file, so opening it can unfold them.
    public static func parents(of path: String) -> Set<String> {
        let parts = path.split(separator: "/").dropLast()
        return Set(parts.indices.map { parts[...$0].joined(separator: "/") })
    }
}
