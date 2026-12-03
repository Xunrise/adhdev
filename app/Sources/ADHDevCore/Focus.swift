import Foundation

// MARK: - Live fields of GET /api/board

/// The running block. Its end is `startedAt + plannedMin`; the daemon's `remaining_s` is ignored so this value only
/// changes when the block does (the app counts down from the timestamps, driven by `Clock`).
public struct ActiveBlock: Decodable, Equatable, Sendable {
    public let id: Int
    public let ref: String?
    public let kind: String
    public let plannedMin: Int
    public let startedAt: Date?
    public var isBreak: Bool { kind == "break" }

    enum CodingKeys: String, CodingKey { case id, ref, kind, plannedMin, started }

    public init(id: Int, ref: String? = nil, kind: String = "focus", plannedMin: Int, startedAt: Date?) {
        (self.id, self.ref, self.kind, self.plannedMin, self.startedAt) = (id, ref, kind, plannedMin, startedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        kind = try c.decode(String.self, forKey: .kind)
        plannedMin = try c.decode(Int.self, forKey: .plannedMin)
        startedAt = Formatting.timestamp(try c.decode(String.self, forKey: .started))
    }
}

/// The latest ended block. `breakMin` is set after a completed focus block: the break to offer.
public struct LastBlock: Decodable, Equatable, Sendable {
    public let id: Int
    public let kind: String
    public let ref: String?
    public let outcome: String
    public let ended: String
    public let breakMin: Int?
}

public struct FocusLive: Decodable, Equatable, Sendable {
    public let active: ActiveBlock?
    public let last: LastBlock?
}

/// The running round (prep and rounds UI is a later PR; decoded here so the live read is complete).
public struct RoundLive: Decodable, Equatable, Sendable {
    public struct Boss: Decodable, Equatable, Sendable {
        public let key: String
        public let solo: Bool
        public let objectives: Bool
    }
    public let id: Int
    public let lineup: [Boss]
    public let fight: Int?
    public let started: String
    public let meter: Double
    public let tier: Double
    public let defeated: [String]
}

/// The part of every board response that `rev` does not cover. Read on each poll, even when the board is skipped.
public struct Live: Decodable, Equatable, Sendable {
    public let rev: String
    public let focus: FocusLive?
    public let round: RoundLive?
}

// MARK: - Timer maths

/// Pure helpers behind the ring: everything takes `now`, nothing reads a clock.
public enum FocusTimer {
    public enum Tone: Equatable, Sendable { case focus, warning, rest }

    public static func remaining(_ b: ActiveBlock, now: Date) -> TimeInterval {
        guard let s = b.startedAt else { return Double(b.plannedMin * 60) }
        return s.addingTimeInterval(Double(b.plannedMin * 60)).timeIntervalSince(now)
    }

    /// 1 at the start, 0 at the end.
    public static func fraction(_ b: ActiveBlock, now: Date) -> Double {
        min(1, max(0, remaining(b, now: now) / Double(max(1, b.plannedMin * 60))))
    }

    public static func tone(isBreak: Bool, remaining: TimeInterval) -> Tone {
        isBreak ? .rest : remaining < Tuning.Focus.warnBelow ? .warning : .focus
    }

    /// The second to tick for in the last `tickLastSeconds` seconds (9...0 of 10), else nil.
    public static func tickSecond(_ remaining: TimeInterval) -> Int? {
        remaining > 0 && remaining < Double(Tuning.Feedback.tickLastSeconds) ? Int(remaining) : nil
    }

    public static func clamp(_ minutes: Int) -> Int { min(Tuning.Focus.maximum, max(Tuning.Focus.minimum, minutes)) }

    /// The new length after `delta` minutes, or nil when it leaves 5...120 or would end the block already.
    public static func adjusted(_ b: ActiveBlock, by delta: Int, now: Date) -> Int? {
        let m = b.plannedMin + delta
        guard m >= Tuning.Focus.minimum, m <= Tuning.Focus.maximum else { return nil }
        guard let s = b.startedAt, s.addingTimeInterval(Double(m * 60)) > now else { return nil }
        return m
    }

    /// The break to offer: the daemon's `breakMin` of the latest block, while nothing runs, until dismissed or stale.
    public static func breakOffer(_ f: FocusLive?, dismissed: Int?, now: Date) -> Int? {
        guard let f, f.active == nil, let last = f.last, let m = last.breakMin, last.id != dismissed,
              let ended = Formatting.timestamp(last.ended), now.timeIntervalSince(ended) < Tuning.Focus.breakOfferWindow else { return nil }
        return m
    }
}

// MARK: - FOCUS page stats

/// Everything the FOCUS page draws, computed once per fetch of the ended blocks. Minutes of a block are the time
/// actually run, capped at the plan (as in `ChartAggregates`), on the local day the block started. Superseded blocks
/// count their minutes as abandoned and stay out of the completion rate.
public struct FocusStats: Equatable, Sendable {
    public struct DayMinutes: Equatable, Identifiable, Sendable {
        public let day: String
        public let finished: Int
        public let abandoned: Int
        public var id: String { day }
    }
    public struct ClientMinutes: Equatable, Identifiable, Sendable {
        public let name: String
        public let minutes: Int
        public var id: String { name }
    }
    public struct Session: Equatable, Identifiable, Sendable {
        public let id: Int
        public let isBreak: Bool
        public let ref: String?
        public let started: Date
        public let actual: Int
        public let planned: Int
        public let outcome: String
    }

    public static let days = 30
    public static let freeFocus = "Free focus"
    public static let otherClient = "Other"

    public let minutesToday: Int
    public let finishedToday: Int
    public let minutes7: Int
    public let minutesPrev7: Int
    public let finished: Int
    /// Finished or abandoned (not superseded) focus blocks.
    public let rated: Int
    public let avgFinished: Int
    public let breaks: Int
    public let streak: Int
    /// Last 30 days, oldest first, zero-filled, ending today.
    public let dayMinutes: [DayMinutes]
    /// Monday first, 24 hours, all fetched history; finished blocks, minutes at the hour the block started.
    public let heatmap: [[Int]]
    /// Minutes per client over the last 30 days.
    public let clients: [ClientMinutes]
    /// Newest first, as the daemon lists them.
    public let sessions: [Session]

    /// Percent change of the last 7 days against the 7 before; nil without a base.
    public var vsPrevWeek: Int? {
        minutesPrev7 > 0 ? Int((Double(minutes7 - minutesPrev7) / Double(minutesPrev7) * 100).rounded()) : nil
    }
    public var completionRate: Int? { rated > 0 ? Int((Double(finished) / Double(rated) * 100).rounded()) : nil }

    /// `client` maps a block's item ref to its account; nil for a ref the board no longer lists.
    public init(blocks: [FocusBlock], today: String, calendar: Calendar = .current, client: (String) -> String? = { _ in nil }) {
        let parse = Formatting.timestamp
        func key(_ d: Date) -> String { ChartAggregates.key(d, calendar) }
        let end = ChartAggregates.date(today, calendar) ?? Date()
        let dayKeys = (0..<Self.days).reversed().map { key(calendar.date(byAdding: .day, value: -$0, to: end) ?? end) }
        let inWindow = Set(dayKeys)
        let last7 = Set(dayKeys.suffix(7)), prev7 = Set(dayKeys.dropLast(7).suffix(7))

        var perDay: [String: (fin: Int, ab: Int)] = [:]
        var heat = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        var byClient: [String: Int] = [:]
        var sessions: [Session] = []
        var finishedDays = Set<String>()
        var (m7, mPrev, mToday, fToday, fin, rated, finMinutes, breaks) = (0, 0, 0, 0, 0, 0, 0, 0)

        for b in blocks {
            guard let s = parse(b.started), let e = b.ended.flatMap(parse) else { continue }
            let m = min(b.plannedMin, max(0, Int((e.timeIntervalSince(s) / 60).rounded())))
            let outcome = b.outcome ?? "abandoned"
            let isBreak = b.kind == "break"
            sessions.append(Session(id: b.id, isBreak: isBreak, ref: b.ref, started: s, actual: m, planned: b.plannedMin, outcome: outcome))
            if isBreak { breaks += 1; continue }

            let d = key(s)
            let done = outcome == "completed"
            perDay[d, default: (0, 0)].fin += done ? m : 0
            perDay[d, default: (0, 0)].ab += done ? 0 : m
            if last7.contains(d) { m7 += m } else if prev7.contains(d) { mPrev += m }
            if d == today { mToday += m; if done { fToday += 1 } }
            if inWindow.contains(d) { byClient[b.ref.map { client($0) ?? Self.otherClient } ?? Self.freeFocus, default: 0] += m }
            if outcome != "superseded" { rated += 1 }
            if done {
                fin += 1; finMinutes += m; finishedDays.insert(d)
                heat[(calendar.component(.weekday, from: s) + 5) % 7][calendar.component(.hour, from: s)] += m
            }
        }

        var n = 0
        var d = finishedDays.contains(today) ? end : calendar.date(byAdding: .day, value: -1, to: end) ?? end
        while finishedDays.contains(key(d)) { n += 1; d = calendar.date(byAdding: .day, value: -1, to: d) ?? d }

        minutesToday = mToday; finishedToday = fToday; minutes7 = m7; minutesPrev7 = mPrev
        finished = fin; self.rated = rated; avgFinished = fin > 0 ? Int((Double(finMinutes) / Double(fin)).rounded()) : 0
        self.breaks = breaks; streak = n
        dayMinutes = dayKeys.map { DayMinutes(day: $0, finished: perDay[$0]?.fin ?? 0, abandoned: perDay[$0]?.ab ?? 0) }
        heatmap = heat
        clients = byClient.map { ClientMinutes(name: $0.key, minutes: $0.value) }.sorted { ($0.minutes, $1.name) > ($1.minutes, $0.name) }
        self.sessions = sessions
    }
}
