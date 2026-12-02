import Foundation

/// One ended block of `GET /api/focus/history`.
public struct FocusBlock: Codable, Equatable, Sendable {
    public let id: Int
    public let ref: String?
    public let kind: String
    public let plannedMin: Int
    public let started: String
    public let ended: String?
    public let outcome: String?
    public let round: Int?
    public let xp: Int

    public init(id: Int, ref: String? = nil, kind: String = "focus", plannedMin: Int, started: String, ended: String?, outcome: String? = "completed", round: Int? = nil, xp: Int = 0) {
        (self.id, self.ref, self.kind, self.plannedMin, self.started, self.ended, self.outcome, self.round, self.xp) =
            (id, ref, kind, plannedMin, started, ended, outcome, round, xp)
    }
}

/// Everything HOME, Day and History draw, derived from one board once per `rev` (plus the ended focus blocks).
/// Views read these values and never aggregate in a body. Days are local calendar days of `calendar`, as
/// `YYYY-MM-DD` keys, which sort and compare as text.
public struct ChartAggregates: Sendable {
    public struct DayValue: Equatable, Sendable {
        public let day: String
        public let value: Double
    }

    /// XP of one local day by hour, and the mean of the 14 days before it.
    public struct HourSeries: Equatable, Sendable {
        public let hours: [Double]
        public let average: [Double]
    }

    public struct DayTotals: Equatable, Sendable {
        public let xp: Int
        public let done: Int
        public let focusMinutes: Int
        public let blocks: Int
    }

    public struct TimelineEntry: Equatable, Identifiable, Sendable {
        public let id: Int
        public let at: Date
        public let kind: String
        public let ref: String
        public let title: String
        public let xp: Int
        /// Length of the focus block behind a `focus` row.
        public let minutes: Int?
    }

    /// Overdue, open (not overdue) and waiting items of one client.
    public struct ClientBar: Equatable, Identifiable, Sendable {
        public let account: String
        public let overdue: Int
        public let open: Int
        public let waiting: Int
        public var id: String { account }
        public var total: Int { overdue + open + waiting }
    }

    public struct ProjectCard: Equatable, Identifiable, Sendable {
        public let account: String
        public let project: String
        public let open: Int
        public let late: Int
        public let done: Int
        public var id: String { account + "/" + project }
        /// Done share of everything the board still lists for the project.
        public var progress: Double { Double(done) / Double(max(1, open + done)) }
    }

    public struct Cell: Equatable, Sendable {
        public let day: String
        public let xp: Int
        public let future: Bool
    }

    public static let hourlyWindow = 14
    public static let focusDays = 14
    public static let xpDays = 30

    public let today: String
    public let calendar: Calendar
    /// Active days, newest first.
    public let activeDays: [String]
    public let focusSeries: [DayValue]
    public let xpSeries: [DayValue]
    public let clients: [ClientBar]
    public let projects: [ProjectCard]
    /// Time of the first ledger row today (the start of "XP per hour").
    public let firstWinToday: Date?
    public let focusMinutesToday: Int
    public let focusBlocksToday: Int

    private let totalsByDay: [String: (xp: Int, done: Int)]
    private let hourlyByDay: [String: [Int]]
    private let timelineByDay: [String: [TimelineEntry]]
    private let focusByDay: [String: (minutes: Int, blocks: Int)]

    public init(board: Board, blocks: [FocusBlock] = [], calendar: Calendar = .current) {
        self.calendar = calendar
        today = board.today
        activeDays = board.days.map(\.day).sorted(by: >)
        totalsByDay = Dictionary(board.days.map { ($0.day, ($0.xp, $0.done)) }, uniquingKeysWith: { a, _ in a })

        // Focus blocks: minutes actually run, capped at the plan; breaks do not count.
        var focus: [String: (minutes: Int, blocks: Int)] = [:]
        var minutesById: [Int: Int] = [:]
        let parse = Self.parser()
        for b in blocks where b.kind == "focus" {
            guard let s = parse(b.started), let e = b.ended.flatMap(parse) else { continue }
            let m = min(b.plannedMin, max(0, Int((e.timeIntervalSince(s) / 60).rounded())))
            let d = Self.key(s, calendar)
            focus[d, default: (0, 0)].minutes += m
            focus[d, default: (0, 0)].blocks += 1
            minutesById[b.id] = m
        }
        focusByDay = focus
        focusMinutesToday = focus[board.today]?.minutes ?? 0
        focusBlocksToday = focus[board.today]?.blocks ?? 0

        // The activity log, bucketed by local day and hour.
        var hourly: [String: [Int]] = [:]
        var timeline: [String: [TimelineEntry]] = [:]
        var first: Date?
        for (i, e) in board.log.enumerated() {
            guard let at = parse(e.at) else { continue }
            let d = Self.key(at, calendar)
            hourly[d, default: Array(repeating: 0, count: 24)][calendar.component(.hour, from: at)] += e.xp
            var minutes: Int?
            if e.kind == "focus", e.ref.hasPrefix("focus:"), let id = Int(e.ref.dropFirst(6)) { minutes = minutesById[id] }
            timeline[d, default: []].append(TimelineEntry(id: i, at: at, kind: e.kind, ref: e.ref, title: e.title, xp: e.xp, minutes: minutes))
            if d == board.today, first.map({ at < $0 }) ?? true { first = at }
        }
        hourlyByDay = hourly
        timelineByDay = timeline.mapValues { $0.sorted { $0.at > $1.at } }
        firstWinToday = first

        let xp = Dictionary(board.days.map { ($0.day, Double($0.xp)) }, uniquingKeysWith: { a, _ in a })
        let cal = calendar
        func series(_ n: Int, _ value: (String) -> Double) -> [DayValue] {
            let end = Self.date(board.today, cal) ?? Date()
            return (0..<n).reversed().map { back in
                let d = Self.key(cal.date(byAdding: .day, value: -back, to: end) ?? end, cal)
                return DayValue(day: d, value: value(d))
            }
        }
        focusSeries = series(Self.focusDays) { Double(focus[$0]?.minutes ?? 0) }
        xpSeries = series(Self.xpDays) { xp[$0] ?? 0 }

        clients = board.accounts.map {
            ClientBar(account: $0.name, overdue: $0.counts.overdue, open: max(0, $0.counts.open - $0.counts.overdue), waiting: $0.counts.waiting)
        }
        projects = board.accounts.flatMap { a in
            a.projects.compactMap { p -> ProjectCard? in
                let open = p.items.filter { !$0.isDone && $0.status != .waiting }.count
                guard open > 0 else { return nil }
                return ProjectCard(account: a.name, project: p.name, open: open, late: p.items.filter { $0.overdue && !$0.isDone }.count,
                                   done: p.items.filter(\.isDone).count)
            }
        }
        .sorted { ($0.open, $1.project) > ($1.open, $0.project) }
    }

    // MARK: Per day

    public func totals(_ day: String) -> DayTotals {
        let t = totalsByDay[day] ?? (0, 0)
        let f = focusByDay[day] ?? (0, 0)
        return DayTotals(xp: t.xp, done: t.done, focusMinutes: f.minutes, blocks: f.blocks)
    }

    /// Hourly XP of `day` against the mean of the `hourlyWindow` days before it.
    public func hourSeries(_ day: String) -> HourSeries {
        let end = Self.date(day, calendar) ?? Date()
        var sum = Array(repeating: 0.0, count: 24)
        for back in 1...Self.hourlyWindow {
            let d = Self.key(calendar.date(byAdding: .day, value: -back, to: end) ?? end, calendar)
            for (h, v) in (hourlyByDay[d] ?? []).enumerated() { sum[h] += Double(v) }
        }
        let n = Double(Self.hourlyWindow)
        return HourSeries(hours: (hourlyByDay[day] ?? Array(repeating: 0, count: 24)).map(Double.init), average: sum.map { $0 / n })
    }

    /// Newest first.
    public func timeline(_ day: String) -> [TimelineEntry] { timelineByDay[day] ?? [] }

    // MARK: Home

    /// XP per hour since the first win today; at least one hour is assumed so a first win does not read as a spike.
    public func xpPerHour(xpToday: Int, now: Date) -> Int {
        guard let first = firstWinToday else { return 0 }
        return Int((Double(xpToday) / max(1, now.timeIntervalSince(first) / 3600)).rounded())
    }

    /// GitHub-style grid: `weeks` columns of seven days, the last column holding today, rows from the calendar's first weekday.
    public func grid(weeks: Int) -> [[Cell]] {
        let end = Self.date(today, calendar) ?? Date()
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: end)?.start ?? end
        let start = calendar.date(byAdding: .weekOfYear, value: -(max(1, weeks) - 1), to: weekStart) ?? weekStart
        return (0..<max(1, weeks)).map { w in
            (0..<7).map { d in
                let day = Self.key(calendar.date(byAdding: .day, value: w * 7 + d, to: start) ?? start, calendar)
                return Cell(day: day, xp: totalsByDay[day]?.xp ?? 0, future: day > today)
            }
        }
    }

    public var maxDayXP: Int { max(1, totalsByDay.values.map(\.xp).max() ?? 1) }

    /// The neighbouring day, `by` days away.
    public func shift(_ day: String, by n: Int) -> String {
        Self.key(calendar.date(byAdding: .day, value: n, to: Self.date(day, calendar) ?? Date()) ?? Date(), calendar)
    }

    // MARK: Helpers

    static func key(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String, _ cal: Calendar) -> Date? {
        let p = key.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// One pair of formatters for the whole log (building one per entry is the slow part).
    private static func parser() -> (String) -> Date? {
        let a = ISO8601DateFormatter(), b = ISO8601DateFormatter()
        a.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        b.formatOptions = [.withInternetDateTime]
        return { a.date(from: $0) ?? b.date(from: $0) }
    }
}
