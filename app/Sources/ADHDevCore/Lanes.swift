import Foundation

/// The focus lanes: round one function, the code that calls it, what it uses and the tests that reach it, as cards. This is
/// the pure part: it takes the language server's decoded answers and the files' lines and returns values; asking the server
/// and drawing are the app's.
public enum Lanes {
    /// Callers (and other references) go left, then what the function uses, then its tests: the order `j k` walk.
    public enum Lane: Int, Sendable { case callers, uses, tests }

    public struct Card: Equatable, Identifiable, Sendable {
        public var id: String
        public var lane: Lane
        public var name: String
        /// How it relates to the function in focus ("calls it ×2", "via add() +1").
        public var relation: String
        /// Inside the repo.
        public var path: String
        /// Where `↵` goes first: the call site of a caller, else the card's name.
        public var site: LSP.Position
        /// Where the lanes re-centre on this card's own symbol, nil when it has none (a tool registered in a table).
        public var target: LSP.Position?
        /// 0-based lines to show; the app colours them.
        public var preview: Range<Int>
        /// The line in `preview` that is the call site.
        public var mark: Int?
        /// The code Claude reads to write its note.
        public var context: String
    }

    public struct Result: Equatable, Sendable {
        public var cards: [Card]
        /// What the function calls outside the repo (std, crates), by name.
        public var externals: [String]
        /// The callers that are not tests: the ones to follow with `hop` for the tests that reach the function through them.
        public var frontier: [LSP.CallItem]
    }

    /// The path inside the repo of a `file://` URI under `root` (a `file://` URI string), nil outside it.
    public static func path(ofURI uri: String, root: String) -> String? {
        guard uri.hasPrefix(root) else { return nil }
        let path = String(uri.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.removingPercentEncoding ?? path
    }

    // MARK: Building

    /// The cards for a function from what the server answered: `incoming` and `outgoing` calls, and its `references` (which
    /// catch what the call hierarchy misses: a call inside a closure in a static, a function used as a value). `lines` gives a
    /// repo file's lines by path, empty when it cannot be read.
    public static func build(incoming: [LSP.Call], outgoing: [LSP.Call], references: [LSP.Location], lines: (String) -> [String], root: String) -> Result {
        var cards: [Card] = []
        var frontier: [LSP.CallItem] = []
        for c in incoming {
            guard let path = path(ofURI: c.item.uri, root: root) else { continue }
            let l = lines(path)
            if isTest(path: path, name: c.item.name, lines: l, range: c.item.range, selection: c.item.selectionRange) {
                cards.append(card(.tests, c.item, path: path, relation: Relation.direct, site: nil, lines: l))
            } else {
                cards.append(card(.callers, c.item, path: path, relation: Relation.callsIt(c.sites.count), site: c.sites.first?.start, lines: l))
                frontier.append(c.item)
            }
        }
        let around = Tuning.Lanes.previewAround
        for r in references {
            guard let path = path(ofURI: r.uri, root: root) else { continue }
            let at = r.span.start.line
            if cards.contains(where: { $0.path == path && $0.site.line == at }) { continue }
            // Inside a test already carded: the whole of it counts.
            if cards.contains(where: { $0.path == path && $0.lane == .tests && at >= $0.site.line && at <= $0.site.line + Tuning.Lanes.testSpan }) { continue }
            let l = lines(path)
            let inTests = isInTestModule(path: path, line: at, lines: l)
            let o = owner(path: path, line: at, lines: l)
            if inTests && cards.contains(where: { $0.lane == .tests && $0.name == o.name }) { continue }
            let first = max(0, at - around), last = min(l.count - 1, at + around)
            let from = max(0, at - Tuning.Lanes.contextAround), to = min(l.count - 1, at + Tuning.Lanes.contextAround)
            cards.append(Card(id: "r:\(path):\(at)", lane: inTests ? .tests : .callers, name: o.name,
                              relation: inTests ? Relation.usesIt : Relation.refersToIt, path: path, site: r.span.start, target: o.target,
                              preview: first <= last ? first..<last + 1 : 0..<0, mark: at,
                              context: path + "\n" + (from <= to ? l[from...to].joined(separator: "\n") : "")))
        }
        var seen = Set<String>()
        var externals: [String] = []
        for c in outgoing where seen.insert(c.item.name).inserted {
            guard let path = path(ofURI: c.item.uri, root: root) else { externals.append(c.item.name); continue }
            cards.append(card(.uses, c.item, path: path, relation: Relation.called(c.sites.count), site: nil, lines: lines(path)))
        }
        return Result(cards: cards, externals: externals, frontier: frontier)
    }

    /// One more hop up the callers: `incoming` are the calls into `via`, a caller already followed (`hop` 1 is the first).
    /// The tests among them become cards ("via add()"), the rest are the next hop's callers. `known` are the names of the tests
    /// already carded.
    public static func hop(incoming: [LSP.Call], via: String, hop: Int, known: Set<String>, lines: (String) -> [String], root: String) -> (tests: [Card], next: [LSP.CallItem]) {
        var seen = known
        var tests: [Card] = []
        var next: [LSP.CallItem] = []
        for c in incoming {
            guard let path = path(ofURI: c.item.uri, root: root), !seen.contains(c.item.name) else { continue }
            let l = lines(path)
            if isTest(path: path, name: c.item.name, lines: l, range: c.item.range, selection: c.item.selectionRange) {
                seen.insert(c.item.name)
                tests.append(card(.tests, c.item, path: path, relation: Relation.via(via, hop: hop), site: nil, lines: l))
            } else {
                next.append(c.item)
            }
        }
        return (tests, next)
    }

    /// A card for a call-hierarchy item. A caller (`site` given) previews its call site with a line round it; the others their first lines.
    private static func card(_ lane: Lane, _ item: LSP.CallItem, path: String, relation: String, site: LSP.Position?, lines: [String]) -> Card {
        let at = site ?? item.selectionRange.start
        let first = site.map { max(0, $0.line - Tuning.Lanes.previewAround) } ?? item.selectionRange.start.line
        let last = min(lines.count - 1, first + (site == nil ? Tuning.Lanes.previewLines - 1 : 2 * Tuning.Lanes.previewAround))
        let end = min(item.range.end.line, item.range.start.line + Tuning.Lanes.contextLines - 1, lines.count - 1)
        let body = item.range.start.line <= end ? lines[item.range.start.line...end].joined(separator: "\n") : ""
        return Card(id: "\(lane.rawValue):\(path):\(at.line):\(item.name)", lane: lane, name: item.name, relation: relation, path: path, site: at,
                    target: item.selectionRange.start, preview: first <= last ? first..<last + 1 : 0..<0, mark: site?.line,
                    context: "\(path)\(item.detail.map { " — \($0)" } ?? "")\n" + body)
    }

    // MARK: Relations

    /// The words on a card, in one place.
    public enum Relation {
        public static let direct = "calls it directly"
        public static let usesIt = "uses it"
        public static let refersToIt = "refers to it"
        public static func callsIt(_ times: Int) -> String { times > 1 ? "calls it ×\(times)" : "calls it" }
        public static func called(_ times: Int) -> String { times > 1 ? "called ×\(times)" : "called" }
        /// A test that reaches it through `caller`; `hop` 2 or more says how many callers further up it is.
        public static func via(_ caller: String, hop: Int) -> String { "via \(caller)()" + (hop > 1 ? " +\(hop - 1)" : "") }
    }

    // MARK: Tests

    /// What marks a test in one language; a new language adds a row.
    public struct TestRules: Sendable {
        public var extensions: [String]
        /// A function whose name starts with one of these.
        public var namePrefixes: [String] = []
        /// A file whose path contains, or ends with, one of these.
        public var pathParts: [String] = []
        public var pathSuffixes: [String] = []
        /// An attribute or annotation a line above (or on) the function's name has.
        public var markers: [String] = []
        /// A line that opens a test module: everything below it in the file is tests.
        public var moduleMarkers: [String] = []
    }

    public static let testRules: [TestRules] = [
        TestRules(extensions: ["rs"], namePrefixes: ["test"], pathParts: ["/tests/"], markers: ["#[test]", "::test]"], moduleMarkers: ["#[cfg(test)]"]),
        TestRules(extensions: ["java"], pathParts: ["/src/test/"], pathSuffixes: ["Test.java", "Tests.java"], markers: ["@Test", "@ParameterizedTest"]),
        TestRules(extensions: ["swift"], namePrefixes: ["test"], pathParts: ["/Tests/"], pathSuffixes: ["Tests.swift", "Test.swift"], markers: ["@Test"]),
    ]

    private static func rules(_ path: String) -> TestRules? {
        let ext = (path as NSString).pathExtension
        return testRules.first { $0.extensions.contains(ext) }
    }

    /// Whether a function is a test: its name, its file's path, or an attribute on it (the lines from two above the function's
    /// `range` to its name's line). Languages without a row have no tests.
    public static func isTest(path: String, name: String, lines: [String], range: LSP.Span, selection: LSP.Span) -> Bool {
        guard let r = rules(path) else { return false }
        if r.namePrefixes.contains(where: name.hasPrefix) || r.pathParts.contains(where: { ("/" + path).contains($0) }) || r.pathSuffixes.contains(where: path.hasSuffix) { return true }
        let from = max(0, range.start.line - 2), to = min(selection.start.line, lines.count - 1)
        return from <= to && lines[from...to].contains { l in r.markers.contains { l.contains($0) } }
    }

    /// Whether `line` is below a test module's opening line.
    public static func isInTestModule(path: String, line: Int, lines: [String]) -> Bool {
        guard let r = rules(path) else { return false }
        return lines.prefix(line).contains { l in r.moduleMarkers.contains { l.contains($0) } }
    }

    // MARK: Owner

    /// The function a reference at `line` sits in, for a card of its own: the nearest `fn name` or `func name` above it (and
    /// where the name is, to re-centre on), or a `name: "…"` entry of a table of tools above it (no position), else the file's name.
    public static func owner(path: String, line: Int, lines: [String]) -> (name: String, target: LSP.Position?) {
        let fn = try? NSRegularExpression(pattern: #"\b(?:fn|func) (\w+)"#)
        let entry = try? NSRegularExpression(pattern: #"name: "([^"]+)""#)
        for k in stride(from: min(line, lines.count - 1), through: max(0, line - Tuning.Lanes.ownerLookback), by: -1) {
            let t = lines[k] as NSString
            let all = NSRange(location: 0, length: t.length)
            if let m = fn?.firstMatch(in: lines[k], range: all) {
                return (t.substring(with: m.range(at: 1)), LSP.Position(line: k, character: m.range(at: 1).location))
            }
            if let m = entry?.firstMatch(in: lines[k], range: all) { return (t.substring(with: m.range(at: 1)), nil) }
        }
        return ((path as NSString).lastPathComponent, nil)
    }

    // MARK: Cursor

    /// A symbol walked through with `↵`, to come back to.
    public struct Step: Equatable, Sendable {
        public var name: String
        public var path: String
        public var position: LSP.Position
        public init(name: String, path: String, position: LSP.Position) { (self.name, self.path, self.position) = (name, path, position) }
    }

    public enum Move: Sendable { case next, previous, lane, laneBack }

    /// The selected card, and the trail of symbols walked through, oldest first.
    public struct Cursor: Equatable, Sendable {
        public private(set) var selected: String?
        public private(set) var trail: [Step] = []
        public init(selected: String? = nil) { self.selected = selected }

        /// The cards in the order `j k` walk: callers, then uses, then tests.
        public static func order(_ cards: [Card]) -> [Card] {
            Lane.allCases.flatMap { lane in cards.filter { $0.lane == lane } }
        }

        /// Starts on the first caller, else the first card.
        public mutating func start(_ cards: [Card]) {
            let all = Self.order(cards)
            selected = (all.first { $0.lane == .callers } ?? all.first)?.id
        }

        /// `j` and `k` stop at the ends. `l` goes to the first card of the next lane, `h` of the one before; with none there,
        /// `l` goes to the last card and `h` to the first. A selection no longer among the cards counts as the first.
        public mutating func move(_ move: Move, in cards: [Card]) {
            let all = Self.order(cards)
            guard let i = all.firstIndex(where: { $0.id == selected }) ?? (all.isEmpty ? nil : 0) else { return }
            switch move {
            case .next: selected = all[min(i + 1, all.count - 1)].id
            case .previous: selected = all[max(i - 1, 0)].id
            case .lane, .laneBack:
                let forward = move == .lane
                let lane = all[i].lane.rawValue + (forward ? 1 : -1)
                selected = (all.first { $0.lane.rawValue == lane } ?? (forward ? all.last : all.first))?.id
            }
        }

        public mutating func push(_ step: Step) { trail.append(step) }

        /// The last step, removed; nil with nothing to go back to.
        public mutating func pop() -> Step? { trail.popLast() }

        /// What a re-centre clears: the cards' selection, not the trail.
        public mutating func clearSelection() { selected = nil }

        public mutating func reset() { (selected, trail) = (nil, []) }
    }
}

extension Lanes.Lane: CaseIterable {}
