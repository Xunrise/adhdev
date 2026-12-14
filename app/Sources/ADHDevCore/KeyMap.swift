import Foundation

/// The keys beyond vim's own that features bind in the editor, and what the hint bar says about them. A key is written
/// as typed: `␣h` and `␣wa` (leader), `za` and `gr` (a pair), `-` or `m` (one key in normal mode), `⌃o` (a control key).
/// It holds no actions: the view keeps those by the same key text.
public struct KeyMap: Equatable, Sendable {
    public enum Spec: Hashable, Sendable {
        case leader([Character])
        case pair(Character, Character)
        case normal(Character)
        case ctrl(Character)
        /// `⌘t`: a command key, in any mode, read before the text view's own.
        case command(Character)

        /// `nil` for text that is none of the five.
        public init?(_ text: String) {
            let c = Array(text)
            if c.first == "␣", c.count >= 2 { self = .leader(Array(c.dropFirst())) }
            else if c.first == "⌃", c.count == 2 { self = .ctrl(c[1]) }
            else if c.first == "⌘", c.count == 2 { self = .command(c[1]) }
            else if c.count == 2, "gz[]".contains(c[0]) { self = .pair(c[0], c[1]) }
            else if c.count == 1 { self = .normal(c[0]) }
            else { return nil }
        }
    }

    /// One entry of the hint bar. `order` sorts it among the editor's own (move 0, insert 50, items 60, select 70, search 80).
    public struct Hint: Equatable, Sendable {
        public var key: String
        public var label: String
        public var order: Int
        public init(_ key: String, _ label: String, order: Int) {
            self.key = key
            self.label = label
            self.order = order
        }
    }

    /// How a leader key shows in which-key.
    public enum WhichKey: Equatable, Sendable {
        case plain
        /// Several keys listed as one entry: `p c r` · plan code review.
        case merged(key: String, label: String)
        case hidden
    }

    struct Entry: Equatable, Sendable {
        var label: String
        /// Named by `group`: a prefix, not a key with an action.
        var isGroup = false
        var whichKey: WhichKey
        var normal: [Hint]
        var visual: [Hint]
    }

    /// Where leader keys sit in which-key: the order of the design. Others follow in the order they were bound.
    public static let leaderOrder = Array("esua1234nNlmghwpcr")

    private var entries: [Spec: Entry] = [:]
    private var sequence: [Spec] = []

    public init() {}

    /// Binds `keys` (rebinding replaces), with the hints it adds to the bar in normal and in visual mode.
    public mutating func bind(_ keys: String, label: String, whichKey: WhichKey = .plain, hint: Hint? = nil, visualHint: Hint? = nil) {
        guard let spec = Spec(keys) else { return }
        if entries[spec] == nil { sequence.append(spec) }
        entries[spec] = Entry(label: label, whichKey: whichKey, normal: hint.map { [$0] } ?? [], visual: visualHint.map { [$0] } ?? [])
    }

    /// Names a leader prefix that has bindings under it (`␣w`), for which-key.
    public mutating func group(_ keys: String, label: String) {
        bind(keys, label: label)
        if let spec = Spec(keys) { entries[spec]?.isGroup = true }
    }

    public mutating func unbind(_ keys: String) {
        guard let spec = Spec(keys) else { return }
        entries[spec] = nil
        sequence.removeAll { $0 == spec }
    }

    public func isBound(_ keys: String) -> Bool { Spec(keys).map { entries[$0] != nil } ?? false }

    /// The pairs to hand `Vim.pairs`: `"za"`.
    public var pairs: Set<String> {
        Set(sequence.compactMap { if case .pair(let a, let b) = $0 { String([a, b]) } else { nil } })
    }

    /// The tree to hand `Vim.leader`: one entry per first key, with what is bound under it as children.
    public var leader: [Vim.LeaderEntry] { Self.level(sequence.compactMap { if case .leader(let p) = $0 { (p, entries[$0]!) } else { nil } }, depth: 0) }

    private static func level(_ all: [([Character], Entry)], depth: Int) -> [Vim.LeaderEntry] {
        var keys: [Character] = []
        for (p, _) in all where p.count > depth && !keys.contains(p[depth]) { keys.append(p[depth]) }
        let rank = { (k: Character) in leaderOrder.firstIndex(of: k) ?? leaderOrder.count }
        return keys.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map { _, k in
            let here = all.filter { $0.0.count > depth && $0.0[depth] == k }
            let own = here.first { $0.0.count == depth + 1 }?.1
            return Vim.LeaderEntry(k, own?.label ?? "", children: level(here, depth: depth + 1), bound: own.map { !$0.isGroup } ?? false)
        }
    }

    /// Which-key for the keys typed after the leader: what can follow, as `(key, label)`, with `…` on groups.
    public func whichKey(after path: [Character]) -> [(key: String, label: String)] {
        var level = leader
        for k in path { level = level.first { $0.key == k }?.children ?? [] }
        var out: [(key: String, label: String)] = []
        var merged: Set<String> = []
        for e in level {
            let spec = Spec.leader(path + [e.key])
            switch entries[spec]?.whichKey ?? .plain {
            case .hidden: continue
            case .merged(let key, let label): if merged.insert(key).inserted { out.append((key, label)) }
            case .plain: out.append((String(e.key), e.label + (e.children.isEmpty ? "" : "…")))
            }
        }
        return out
    }

    /// The hint bar in normal mode (or visual mode, with its own list), the editor's own entries among the bound ones.
    public func hints(visual: Bool) -> [(key: String, label: String)] {
        var all = visual ? [Hint("j k { } G", "extend", order: 0), Hint("y", "copy", order: 90), Hint("Esc", "cancel", order: 100)]
            : [Hint("hjkl w b", "move", order: 0), Hint("i a o", "insert", order: 50), Hint("{ }", "items", order: 60),
               Hint("V", "select", order: 70), Hint("/", "search", order: 80)]
        for spec in sequence { if let e = entries[spec] { all += visual ? e.visual : e.normal } }
        var out = all.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map { ($0.element.key, $0.element.label) }
        if !visual, !leader.isEmpty { out.append(("␣", "more")) }
        return out
    }
}
