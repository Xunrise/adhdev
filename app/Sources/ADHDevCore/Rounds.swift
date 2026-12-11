import Foundation

// MARK: - Finished rounds

/// The line items of a finished round (`GET /api/rounds`, `breakdown`). The daemon computes all of it.
public struct RoundBreakdown: Decodable, Equatable, Sendable {
    public let minutes: Double
    public let base: Double
    public let bounties: Double
    /// The average tier over the round.
    public let combo: Double
    public let sweep: Double
    public let completion: Double
    public let prep: Double
    public let defeated: [String]
    public let lineup: [String]
    public let signals: [String: Int]
}

public struct RoundRecord: Decodable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let fight: Int?
    public let lineup: [RoundLive.Boss]
    public let started: String
    public let ended: String?
    public let outcome: String
    public let xp: Int
    public let breakdown: RoundBreakdown

    public var completed: Bool { outcome == "completed" }
    /// The undefeated bosses, in lineup order: they come back pre-filled in the next prep.
    public var carry: [RoundLive.Boss] { lineup.filter { !breakdown.defeated.contains($0.key) } }
}

// MARK: - Summary card

public struct SummaryLine: Equatable, Identifiable, Sendable {
    public enum Format: Equatable, Sendable { case number, times, plus }
    public let id: String
    public let label: String
    public let detail: String
    public let value: Double
    public let format: Format

    /// Multipliers count up from 1, amounts from 0.
    public var from: Double { format == .times ? 1 : 0 }

    public func text(progress p: Double) -> String {
        var v = from + (value - from) * min(1, max(0, p))
        if v == 0 { v = 0 }  // no "-0"
        switch format {
        case .number: return String(format: "%.0f", v)
        case .times: return String(format: "×%.2f", v)
        case .plus: return String(format: "+%.0f", v)
        }
    }
}

public enum RoundSummary {
    /// Every line of the card, in the order the XP is built: focus, bounties, combo, sweep, (abandoned), prep.
    public static func lines(_ r: RoundRecord, words w: Wording = .neon) -> [SummaryLine] {
        let b = r.breakdown
        var out = [
            SummaryLine(id: "focus", label: "Focus", detail: "\(Int(b.minutes.rounded())) min × 2", value: b.base, format: .number),
            SummaryLine(id: "bounties", label: w.sumBounties, detail: b.defeated.isEmpty ? w.noBossFell : b.defeated.joined(separator: " · "), value: b.bounties, format: .number),
            SummaryLine(id: "combo", label: w.sumCombo, detail: "average tier" + topSignals(b.signals), value: b.combo, format: .times),
            SummaryLine(id: "sweep", label: w.sumSweep, detail: b.sweep > 1 ? w.wholeLineup(b.lineup.count) : w.defeatedCount(b.defeated.count, b.lineup.count), value: b.sweep, format: .times),
        ]
        if !r.completed {
            out.append(SummaryLine(id: "completion", label: "Abandoned", detail: b.completion == 0 ? "under 5 minutes pays nothing" : w.abandonedPays, value: b.completion, format: .times))
        }
        out.append(SummaryLine(id: "prep", label: w.sumPrep, detail: w.planningBefore, value: b.prep, format: .plus))
        return out
    }

    /// " · tool 4, prompt 2": the signals that moved the meter most often.
    static func topSignals(_ s: [String: Int]) -> String {
        let top = s.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3)
        return top.isEmpty ? "" : " · " + top.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }

    /// Progress 0...1 of line `index` at `t` seconds after the card opened; the last line is the total.
    public static func progress(line index: Int, at t: TimeInterval) -> Double {
        let start = Double(index) * Tuning.Round.countStagger
        let p = min(1, max(0, (t - start) / Tuning.Round.countDuration))
        return 1 - (1 - p) * (1 - p)  // ease out
    }

    /// When the whole card has finished counting (`lines` + the total).
    public static func duration(lines: Int) -> TimeInterval { Double(lines) * Tuning.Round.countStagger + Tuning.Round.countDuration }
}

// MARK: - Reward preview

/// An estimate of what a lineup is worth, from the plan's formula:
/// round((2 x minutes + bounties) x tier x sweep + prep). Display only: the daemon scores the round.
public enum RewardPreview {
    public struct Slot: Equatable, Sendable {
        public let solo: Bool
        public let objectives: Bool
        public init(solo: Bool, objectives: Bool) { (self.solo, self.objectives) = (solo, objectives) }
    }

    public struct Result: Equatable, Sendable {
        public let base: Double
        public let bounties: Double
        /// Applies only when the whole lineup is defeated.
        public let sweep: Double
        public let prep: Double

        /// The XP when every boss falls and the round averages `tier` (1, 1.5, 2 or 3).
        public func total(tier: Double) -> Int { Int(((base + bounties) * tier * sweep + prep).rounded()) }
        /// Nothing defeated: the base alone, no sweep.
        public func floor(tier: Double) -> Int { Int((base * tier + prep).rounded()) }
    }

    public static func estimate(_ lineup: [Slot], minutes: Int, prep: Int, clears: Int = 0) -> Result {
        let b = lineup.reduce(0.0) { $0 + ($1.solo ? Tuning.Round.bountySolo : Tuning.Round.bountyClaude) * ($1.objectives ? Tuning.Round.objectivesBonus : 1) }
        let sweep = lineup.isEmpty ? 1 : 1 + Tuning.Round.sweepPerBoss * Double(lineup.count)
        return Result(base: Double(minutes) * Tuning.Round.xpPerMinute, bounties: b + Double(clears * Tuning.phaseClearXP), sweep: sweep, prep: Double(prep))
    }
}

// MARK: - Combo meter

/// The meter's geometry and colours: 0...2.2, ticks at the tier bounds.
public enum ComboGauge {
    public enum Tint: Equatable, Sendable { case calm, warm, hot, blazing }

    public static func fraction(_ meter: Double) -> Double { min(1, max(0, meter / Tuning.Round.meterMax)) }
    public static func tickOffsets(width: Double = Tuning.Round.meterWidth) -> [Double] { Tuning.Round.meterTicks.map { width * $0 / Tuning.Round.meterMax } }
    public static func tint(tier: Double) -> Tint { tier >= 3 ? .blazing : tier >= 2 ? .hot : tier >= 1.5 ? .warm : .calm }
    /// "×1", "×1.5", "×3".
    public static func label(tier: Double) -> String { tier == tier.rounded() ? "×\(Int(tier))" : "×\(tier)" }
}

// MARK: - Reading credit

/// Counts the words of say/ask segments that are new since the last look, per boss.
public struct WordTracker: Sendable {
    private var seen: [String: Int] = [:]
    public init() {}

    public static func words(_ segments: [Segment]) -> Int {
        segments.filter { $0.kind == "say" || $0.kind == "ask" }.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
    }

    /// The new words of `key`. The first look only sets the baseline (text that was there before the round does
    /// not pay), and a shrinking count (a new turn, or the card's last-four window moving) re-bases without credit.
    // ponytail: the fights card carries the last 4 segments, so a very long turn undercounts slightly.
    public mutating func observe(_ key: String, segments: [Segment]) -> Int {
        let n = Self.words(segments)
        defer { seen[key] = n }
        guard let before = seen[key] else { return 0 }
        return max(0, n - before)
    }

    public mutating func reset() { seen = [:] }
}

/// Reading time owed for new words, spent one second at a time while the user really looks: battle visible, the
/// app active, input within `readInputWindow`. Spent seconds are returned in batches for `round.read`.
public struct ReadBudget: Sendable {
    private let clock: @Sendable () -> Date
    public private(set) var budget = 0.0
    public private(set) var pending = 0.0
    private var last: Date?

    public init(clock: @escaping @Sendable () -> Date = { Date() }) { self.clock = clock }

    public mutating func add(words: Int) { budget += Double(words) / Tuning.Round.wordsPerMinute * 60 }

    /// Call about once a second. Returns the seconds to post when a batch is due (or the budget just ran dry).
    public mutating func tick(visible: Bool, active: Bool, lastInput: Date) -> Double? {
        let now = clock()
        // The first tick counts one second; a stalled timer never credits more than two.
        let dt = min(2, last.map { now.timeIntervalSince($0) } ?? 1)
        last = now
        if budget > 0, visible, active, now.timeIntervalSince(lastInput) <= Tuning.Round.readInputWindow {
            let spend = min(budget, max(0, dt))
            budget -= spend
            pending += spend
        }
        guard pending > 0, pending >= Tuning.Round.readBatch || budget <= 0 else { return nil }
        defer { pending = 0 }
        return pending
    }

    /// Forget everything (the round ended).
    public mutating func reset() { budget = 0; pending = 0; last = nil }
}

// MARK: - Prep time

/// Active prep time: the prep screen visible, the app active, input within `prepInputWindow`. Whole minutes are
/// reported once, never beyond the daemon's cap of 10.
public struct PrepClock: Sendable {
    private let clock: @Sendable () -> Date
    public private(set) var seconds = 0.0
    private var last: Date?
    private var reported = 0

    public init(clock: @escaping @Sendable () -> Date = { Date() }) { self.clock = clock }

    public var minutes: Int { Int(seconds / 60) }

    public mutating func tick(visible: Bool, active: Bool, lastInput: Date) {
        let now = clock()
        let dt = min(2, last.map { now.timeIntervalSince($0) } ?? 1)
        last = now
        if visible, active, now.timeIntervalSince(lastInput) <= Tuning.Round.prepInputWindow { seconds += max(0, dt) }
    }

    /// The whole minutes not yet reported, counting at most `prepMinuteCap` in total; nil when there are none.
    public mutating func due() -> Int? {
        let total = min(minutes, Tuning.Round.prepMinuteCap)
        guard total > reported else { return nil }
        defer { reported = total }
        return total - reported
    }

    /// A round started: the prep is banked, count afresh.
    public mutating func reset() { seconds = 0; reported = 0; last = nil }
}

/// Does a ticket body carry objectives (checklist lines)? Such bosses pay x1.25.
public enum Checklist {
    public static func has(_ body: String) -> Bool {
        body.split(separator: "\n").contains { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return ["- [ ]", "- [x]", "- [X]", "* [ ]", "* [x]"].contains { t.hasPrefix($0) }
        }
    }
}
