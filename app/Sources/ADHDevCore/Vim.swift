import Foundation

/// Vim's modal keys for the editor, as a state machine: a key goes in, the commands for the editor come out.
/// It knows no text. Motions and searches are resolved by `VimMotion`, edits and scrolling by the view. Insert mode
/// hands every key back (`consumed == false`) except the ones that leave it, so typing, IME and undo stay native.
public struct Vim: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case normal, insert, visualLine }

    public enum Key: Equatable, Sendable {
        case char(Character), ctrl(Character), escape, enter, backspace
    }

    public enum Motion: Equatable, Sendable {
        case left, right, down, up, wordForward, wordBack
        case lineStart, firstNonBlank, lineEnd
        /// 1-based.
        case line(Int)
        case lastLine
        /// `}` `]]` and `{` `[[`: the next and previous top-level item.
        case itemNext, itemPrev
    }

    public enum Scroll: Equatable, Sendable { case halfDown, halfUp, pageDown, pageUp }
    public enum Align: Equatable, Sendable { case top, center, bottom }
    /// H, M, L: a line of the viewport.
    public enum ScreenLine: Equatable, Sendable { case top, middle, bottom }
    public enum InsertAt: Equatable, Sendable { case before, after, lineStart, lineEnd, below, above }

    public enum Ex: Equatable, Sendable {
        case write, writeAll, quit, quitForce, writeQuit, exit, reload
        case line(Int)
        case unknown(String)
    }

    public enum Command: Equatable, Sendable {
        case move(Motion, count: Int)
        case scroll(Scroll, count: Int)
        case screen(ScreenLine)
        case align(Align)
        case search(String, forward: Bool)
        case insert(InsertAt)
        case leaveInsert
        case enterVisualLine, leaveVisual
        /// yy: this many lines from the cursor line.
        case yankLines(Int)
        case yankSelection
        case ex(Ex)
        /// A finished leader sequence, without the leading space: `["w", "a"]` for ␣wa.
        case leader([Character])
        /// A pair other stories registered in `pairs` (`za`, `zf`, `gr`).
        case pair(Character, Character)
        /// What was typed at an `ask` prompt (rename's new name), on ↵.
        case answer(String)
    }

    public struct Output: Equatable, Sendable {
        public var commands: [Command]
        /// False only in insert mode, for a key the editor should process itself.
        public var consumed: Bool
    }

    public struct Prompt: Equatable, Sendable {
        /// `ask`: a question a feature put on the command line, its label in front of the text.
        public enum Kind: Equatable, Sendable { case search, ex, ask(String) }
        public var kind: Kind
        public var text = ""
        public var line: String {
            switch kind {
            case .search: "/" + text
            case .ex: ":" + text
            case .ask(let label): label + text
            }
        }
    }

    public struct Search: Equatable, Sendable {
        public var pattern: String
        public var forward: Bool
    }

    public struct LeaderEntry: Equatable, Sendable {
        public var key: Character
        public var label: String
        public var children: [LeaderEntry]
        /// Bound to an action of its own while also starting longer keys (␣r and ␣rn): it runs when the next key is not one
        /// of its children, or when no key comes (`leaderTimedOut`).
        public var bound: Bool
        public init(_ key: Character, _ label: String, children: [LeaderEntry] = [], bound: Bool = false) {
            self.key = key
            self.label = label
            self.children = children
            self.bound = bound
        }
    }

    public private(set) var mode = Mode.normal
    /// Digits typed so far; nil when none.
    public private(set) var count: Int?
    /// The first key of a pending pair: g z [ ] y.
    public private(set) var prefix: Character?
    /// Keys typed after the leader so far; nil when the leader is not pending.
    public private(set) var leaderPath: [Character]?
    public private(set) var prompt: Prompt?
    public private(set) var lastSearch: Search?
    /// A one-line notice for the status line (an error, "3 lines yanked"); cleared by the next key.
    public var message: String?
    public var leader: [LeaderEntry]
    /// Pairs beyond the built-in ones, as `"za"`: `g z [ ]` followed by a key. Matching ones come out as `.pair`.
    public var pairs: Set<String> = []

    public init(leader: [LeaderEntry] = []) { self.leader = leader }

    /// Puts a question on the command line (`rename: `), prefilled; ↵ answers it with `.answer`, Esc drops it.
    public mutating func ask(_ label: String, text: String = "") {
        leaderPath = nil
        clearPending()
        prompt = Prompt(kind: .ask(label), text: text)
    }

    /// The leader keys typed so far name a bound key that also starts longer ones: it waits for the next key.
    public var leaderWaiting: Bool {
        guard let path = leaderPath, let last = path.last, let e = leaderEntries(at: Array(path.dropLast()))?.first(where: { $0.key == last }) else { return false }
        return e.bound
    }

    /// No key came after a bound leader key that starts longer ones: it runs.
    public mutating func leaderTimedOut() -> Output {
        guard leaderWaiting, let path = leaderPath else { return Output(commands: [], consumed: false) }
        leaderPath = nil
        return out(.leader(path))
    }

    /// A binding that acted on the selection (zf, m) ends visual mode.
    public mutating func finishVisual() { if mode == .visualLine { mode = .normal } }

    // MARK: Keys

    public mutating func handle(_ key: Key) -> Output {
        message = nil
        let key = key == .ctrl("[") ? .escape : key
        if mode == .insert {
            guard key == .escape || key == .ctrl("c") else { return Output(commands: [], consumed: false) }
            mode = .normal
            return out(.leaveInsert)
        }
        if prompt != nil { return promptKey(key) }
        if leaderPath != nil { return leaderKey(key) }
        switch key {
        case .escape:
            let wasVisual = mode == .visualLine
            clearPending()
            mode = .normal
            return wasVisual ? out(.leaveVisual) : out()
        case .ctrl(let c): return ctrl(c)
        case .char(let c): return char(c)
        case .enter, .backspace: clearPending(); return out()
        }
    }

    private func out(_ commands: Command...) -> Output { Output(commands: commands, consumed: true) }

    private mutating func clearPending() { count = nil; prefix = nil }

    /// The typed count (at least 1), spent.
    private mutating func takeCount() -> Int { defer { count = nil }; return count ?? 1 }

    private mutating func ctrl(_ c: Character) -> Output {
        let kind: Scroll?
        switch c {
        case "d": kind = .halfDown
        case "u": kind = .halfUp
        case "f": kind = .pageDown
        case "b": kind = .pageUp
        default: kind = nil
        }
        prefix = nil
        guard let kind else { count = nil; return out() }
        return out(.scroll(kind, count: takeCount()))
    }

    private mutating func char(_ c: Character) -> Output {
        if let p = prefix {
            prefix = nil
            return pair(p, c)
        }
        if let d = c.wholeNumberValue, c.isASCII, d > 0 || count != nil {
            count = min((count ?? 0) * 10 + d, 99_999)
            return out()
        }
        let move: Motion? = switch c {
        case "h": .left
        case "l": .right
        case "j": .down
        case "k": .up
        case "w": .wordForward
        case "b": .wordBack
        case "0": .lineStart
        case "^": .firstNonBlank
        case "$": .lineEnd
        case "}": .itemNext
        case "{": .itemPrev
        default: nil
        }
        if let move { return out(.move(move, count: takeCount())) }
        switch c {
        case "G":
            let n = count
            count = nil
            return out(.move(n.map(Motion.line) ?? .lastLine, count: 1))
        case "H": count = nil; return out(.screen(.top))
        case "M": count = nil; return out(.screen(.middle))
        case "L": count = nil; return out(.screen(.bottom))
        case "g", "z", "[", "]": prefix = c; return out()
        case "y":
            if mode == .visualLine {
                mode = .normal
                count = nil
                return out(.yankSelection, .leaveVisual)
            }
            prefix = c
            return out()
        case "V", "v":
            count = nil
            if mode == .visualLine { mode = .normal; return out(.leaveVisual) }
            mode = .visualLine
            return out(.enterVisualLine)
        case "i", "a", "I", "A", "o", "O":
            count = nil
            guard mode == .normal else { return out() }
            mode = .insert
            let at: InsertAt = switch c { case "i": .before; case "a": .after; case "I": .lineStart; case "A": .lineEnd; case "o": .below; default: .above }
            return out(.insert(at))
        case "/": count = nil; prompt = Prompt(kind: .search); return out()
        case ":": count = nil; prompt = Prompt(kind: .ex); return out()
        case "n", "N":
            count = nil
            guard let s = lastSearch else { message = "E35: No previous regular expression"; return out() }
            return out(.search(s.pattern, forward: c == "n" ? s.forward : !s.forward))
        case " ":
            count = nil
            if !leader.isEmpty { leaderPath = [] }
            return out()
        default:
            clearPending()
            return out()
        }
    }

    /// The second key of g z [ ] y. An unknown pair is dropped, as in vim.
    private mutating func pair(_ p: Character, _ c: Character) -> Output {
        defer { count = nil }
        switch (p, c) {
        case ("g", "g"): return out(.move(.line(count ?? 1), count: 1))
        case ("z", "z"): return out(.align(.center))
        case ("z", "t"): return out(.align(.top))
        case ("z", "b"): return out(.align(.bottom))
        case ("[", "["): return out(.move(.itemPrev, count: count ?? 1))
        case ("]", "]"): return out(.move(.itemNext, count: count ?? 1))
        case ("y", "y"): return out(.yankLines(count ?? 1))
        case _ where pairs.contains(String([p, c])): return out(.pair(p, c))
        default: return out()
        }
    }

    private mutating func promptKey(_ key: Key) -> Output {
        guard var p = prompt else { return out() }
        switch key {
        case .escape, .ctrl("c"):
            prompt = nil
        case .backspace:
            if p.text.isEmpty { prompt = nil } else { p.text.removeLast(); prompt = p }
        case .char(let c):
            p.text.append(c)
            prompt = p
        case .enter:
            prompt = nil
            return submit(p)
        case .ctrl("u"):
            p.text = ""
            prompt = p
        case .ctrl: break
        }
        return out()
    }

    private mutating func submit(_ p: Prompt) -> Output {
        let text = p.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return out() }
        switch p.kind {
        case .search:
            lastSearch = Search(pattern: text, forward: true)
            return out(.search(text, forward: true))
        case .ask: return out(.answer(text))
        case .ex:
            switch Self.parseEx(text) {
            case .line(let n): return out(.move(.line(n), count: 1))
            case .unknown(let s): message = "E492: Not an editor command: \(s)"; return out()
            case let ex: return out(.ex(ex))
            }
        }
    }

    private mutating func leaderKey(_ key: Key) -> Output {
        guard case .char(let c) = key, let entry = leaderEntries(at: leaderPath ?? [])?.first(where: { $0.key == c }) else {
            // A bound key waiting for more runs on any other key but Esc, which drops it.
            let fire = leaderWaiting && key != .escape ? leaderPath : nil
            leaderPath = nil
            return fire.map { out(.leader($0)) } ?? out()
        }
        let path = (leaderPath ?? []) + [c]
        if entry.children.isEmpty {
            leaderPath = nil
            return out(.leader(path))
        }
        leaderPath = path
        return out()
    }

    private func leaderEntries(at path: [Character]) -> [LeaderEntry]? {
        var level = leader
        for k in path {
            guard let e = level.first(where: { $0.key == k }) else { return nil }
            level = e.children
        }
        return level
    }

    // MARK: Ex

    /// `w wa q q! wq x e! 12`; a leading colon is ignored.
    public static func parseEx(_ text: String) -> Ex {
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: ": ")).trimmingCharacters(in: .whitespaces)
        if let n = Int(t), n >= 0 { return .line(max(n, 1)) }
        switch t {
        case "w", "write": return .write
        case "wa", "wall": return .writeAll
        case "q", "quit": return .quit
        case "q!", "quit!": return .quitForce
        case "wq": return .writeQuit
        case "x", "xit", "exit": return .exit
        case "e!", "edit!": return .reload
        default: return .unknown(t)
        }
    }

    // MARK: What the bars show

    /// Left of the status line: the mode, or the command line being typed, or the last notice.
    public var status: String {
        if let p = prompt { return p.line }
        if let message { return message }
        switch mode {
        case .normal: return ""
        case .insert: return "-- INSERT --"
        case .visualLine: return "-- VISUAL LINE --"
        }
    }

    /// Keys typed and waiting for their next key: `2g`, ` w`.
    public var pending: String {
        if let path = leaderPath { return "␣" + String(path) }
        return (count.map(String.init) ?? "") + (prefix.map(String.init) ?? "")
    }

    /// The hint bar: key and what it does. With the leader pending, the keys that can follow (which-key).
    public var hints: [(key: String, label: String)] {
        if let path = leaderPath, let entries = leaderEntries(at: path) {
            return entries.map { (String($0.key), $0.label + ($0.children.isEmpty ? "" : "…")) }
        }
        if prompt != nil { return [("↵", "run"), ("Esc", "cancel")] }
        switch mode {
        case .insert: return [("Esc ⌃[", "normal mode")]
        case .visualLine: return [("j k { } G", "extend"), ("y", "copy"), ("Esc", "cancel")]
        case .normal:
            return [("hjkl", "move"), ("gg G", "ends"), ("{ }", "items"), ("i", "insert"), ("V", "select"), ("/", "search"), (":", "command")]
                + (leader.isEmpty ? [] : [("␣", "more")])
        }
    }
}
