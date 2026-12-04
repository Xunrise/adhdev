import Foundation

/// Boss health and mana: the two bars. Pure; the views only draw the numbers.
public enum BossBars {
    /// Remaining health, 0...1. The quest is the objectives; a boss without any stays full until it is defeated.
    public static func hp(_ o: Objectives) -> Double {
        o.total <= 0 ? 1 : max(0, min(1, 1 - Double(o.done) / Double(o.total)))
    }

    public enum ManaLevel: Equatable, Sendable { case normal, low, critical }

    /// Free context window, 0...1; nil without a usage reading.
    public static func manaFree(_ c: Context?) -> Double? {
        guard let c, c.size > 0 else { return nil }
        return max(0, min(1, 1 - Double(c.used) / Double(c.size)))
    }

    public static func manaLevel(free: Double) -> ManaLevel {
        free < Tuning.Mana.red ? .critical : free < Tuning.Mana.amber ? .low : .normal
    }

    /// "146k of 200k free" ("~" when the reading is an estimate).
    public static func manaLabel(_ c: Context?) -> String {
        guard let c, c.size > 0 else { return "—" }
        return "\(c.estimated == true ? "~" : "")\(max(0, c.size - c.used) / 1000)k of \(c.size / 1000)k free"
    }
}

/// How a session looks: the crab's colour and legs, and the state pill.
public struct BossLook: Equatable, Sendable {
    public enum Crab: Equatable, Sendable { case boss, alarm, idle }
    public enum Pill: Equatable, Sendable { case working, starting, turn, needs, off }
    public let crab: Crab
    public let pill: Pill
    /// Legs scurry.
    public let scurries: Bool
    /// Shakes sideways (needs you).
    public let shakes: Bool
    /// Nothing to animate but the idle blink; the mini crab freezes.
    public var still: Bool { crab == .idle }

    public static func of(_ s: SessionState) -> BossLook {
        switch s {
        case .needs: BossLook(crab: .alarm, pill: .needs, scurries: false, shakes: true)
        case .turn: BossLook(crab: .boss, pill: .turn, scurries: false, shakes: false)
        case .working: BossLook(crab: .boss, pill: .working, scurries: true, shakes: false)
        case .starting: BossLook(crab: .boss, pill: .starting, scurries: true, shakes: false)
        case .ended: BossLook(crab: .idle, pill: .off, scurries: false, shakes: false)
        case .solo: BossLook(crab: .idle, pill: .off, scurries: false, shakes: false)
        case .none, .other: BossLook(crab: .idle, pill: .off, scurries: false, shakes: false)
        }
    }
}

/// The card from the fights list merged with the full view, when one is being watched. The view is fresher after
/// own actions, the card is always there.
public struct Face: Equatable, Sendable {
    public let state: SessionState
    public let status: String?
    public let segments: [Segment]
    public let permission: Permission?
    public let context: Context?

    public init(card: Card, view: SessionView?) {
        if let v = view {
            state = v.state
            status = v.status
            segments = v.segments
            permission = v.permission
            context = v.context
        } else {
            state = card.state
            status = card.status
            segments = card.segments
            permission = card.permission
            context = card.context
        }
    }
}

/// The target's voice.
public enum Dialogue {
    /// Characters of a reply kept on screen.
    public static let tailLimit = 700

    /// `say` and `ask` lines of the current turn.
    public static func spoken(_ segments: [Segment]) -> String {
        segments.filter { $0.kind == "say" || $0.kind == "ask" }.map(\.text).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the boss says in the dialogue box: the permission ask while it needs you, else its reply.
    public static func text(_ f: Face) -> String {
        let s = f.state == .needs ? "Permission needed: " + (f.permission?.title ?? "") : spoken(f.segments)
        return String(s.trimmingCharacters(in: .whitespacesAndNewlines).suffix(tailLimit))
    }

    /// The "!" bubble of a boss that is not the target.
    public static func bubble(_ f: Face) -> String {
        f.state == .needs ? "! Permission: " + (f.permission?.title ?? "") : "! " + spoken(f.segments)
    }

    /// Typewriter: characters revealed `elapsed` seconds after the start.
    public static func visibleCount(total: Int, elapsed: TimeInterval, rate: Double = Tuning.Battle.revealRate) -> Int {
        max(0, min(total, Int(elapsed * rate)))
    }

    public static func revealDuration(total: Int, rate: Double = Tuning.Battle.revealRate) -> TimeInterval { Double(total) / rate }
}

/// Things that happened to a boss between two views of its session. The battle turns them into juice.
public enum BossEvent: Equatable, Sendable {
    /// A finished turn or a permission request.
    case attack(needsYou: Bool)
    case warn(String)
    case error(String)
    case status
    /// A new tool call, by title.
    case tool(String)
}

public enum BossEvents {
    public static func between(_ old: SessionView, _ new: SessionView) -> [BossEvent] {
        var out: [BossEvent] = []
        // The log is the last 60 of 200 entries: when the old tail is gone everything in view counts as new.
        let fresh: ArraySlice<SessionLogEntry> = {
            guard let seen = old.log.last else { return new.log[...] }
            guard let i = new.log.lastIndex(of: seen) else { return new.log.suffix(5) }
            return new.log[(i + 1)...]
        }()
        for e in fresh {
            switch e.role {
            case "warn": out.append(.warn(e.text ?? ""))
            case "error": out.append(.error(e.text ?? ""))
            case "status": out.append(.status)
            default: break
            }
        }
        if new.state != old.state, new.state == .turn || new.state == .needs { out.append(.attack(needsYou: new.state == .needs)) }
        let known = Set(old.tools.map(\.id))
        for t in new.tools where !known.contains(t.id) { out.append(.tool(t.title ?? t.kind ?? "tool")) }
        return out
    }
}

/// The combat log: every boss's log merged by time.
public enum CombatLog {
    public static let limit = 60

    public struct Row: Equatable, Sendable {
        public let key: String
        public let entry: SessionLogEntry
        public let time: Date?
    }

    public enum Filter: Equatable, Sendable { case all, target(String) }

    /// Oldest first, ties keep the given order, the newest `limit` rows.
    public static func merge(_ logs: [(key: String, log: [SessionLogEntry])], filter: Filter = .all, limit: Int = CombatLog.limit) -> [Row] {
        var rows: [Row] = []
        for (key, log) in logs {
            if case .target(let t) = filter, t != key { continue }
            rows += log.map { Row(key: key, entry: $0, time: $0.at.flatMap(Formatting.timestamp)) }
        }
        let sorted = rows.enumerated().sorted { a, b in
            let (x, y) = (a.element.time ?? .distantPast, b.element.time ?? .distantPast)
            return x == y ? a.offset < b.offset : x < y
        }
        return sorted.suffix(limit).map(\.element)
    }

    public enum Tone: Equatable, Sendable { case you, say, ask, quiet, warn, error, good }

    /// A `phase` entry's text (`"plan>build"`) as "Plan → Build", with the XP when it paid any.
    public static func phaseLine(_ e: SessionLogEntry, words w: Wording) -> String {
        let names = (e.text ?? "").split(separator: ">").map { Phase(rawValue: String($0)).flatMap { w.phases[$0] } ?? String($0) }.joined(separator: " → ")
        return (e.xp ?? 0) > 0 ? "\(names) · \(w.phaseClear(e.xp ?? 0))" : names
    }

    public static func look(_ role: String) -> (icon: String, tone: Tone) {
        switch role {
        case "user": ("▲", .you)
        case "say": ("✦", .say)
        case "ask": ("?", .ask)
        case "status": ("⟳", .quiet)
        case "warn": ("⚠", .warn)
        case "error": ("✖", .error)
        case "tool": ("⚙", .good)
        case "answer": ("✓", .good)
        case "turn": ("■", .quiet)
        case "phase": ("⚔", .good)
        default: ("·", .quiet)
        }
    }
}

/// A ticket body as the quest: list lines are objectives, the rest is text.
public enum QuestBody {
    public enum Line: Equatable, Hashable, Sendable {
        case objective(String, done: Bool)
        case text(String)
    }

    public static func parse(_ body: String) -> [Line] {
        body.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return nil }
            for (p, done) in [("- [ ] ", false), ("* [ ] ", false), ("- [x] ", true), ("- [X] ", true), ("* [x] ", true)] where l.hasPrefix(p) {
                return .objective(String(l.dropFirst(p.count)), done: done)
            }
            if l.hasPrefix("- ") || l.hasPrefix("* ") { return .objective(String(l.dropFirst(2)), done: false) }
            return .text(l)
        }
    }
}

/// The completion chord climbs with the round's tier (x1, x1.5, x2, x3 -> 1...4); 1 outside a round.
public enum Combo {
    public static func step(tier: Double?) -> Int {
        guard let tier else { return 1 }
        return 1 + [1.5, 2, 3].filter { tier >= $0 }.count
    }
}
