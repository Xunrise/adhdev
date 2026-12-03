import Foundation

/// Which local project an import suggests for a board project. Never guesses between two candidates.
public enum ImportTarget {
    /// Rules, in order; the first that finds a candidate decides, and more than one candidate means no suggestion:
    /// 1. the project's `repo`, else the account's `default_repo`, when a local project has exactly that name;
    /// 2. a local project named exactly like the board project (case-sensitive);
    /// 3. the same ignoring case;
    /// 4. the same after lowercasing, dropping the account prefix and everything but letters and digits.
    public static func suggest(project: Project, account: Account, locals: [String]) -> String? {
        if let repo = project.settings?.repo ?? account.settings?.defaultRepo, locals.contains(repo) { return repo }
        let rules: [(String) -> [String]] = [
            { n in locals.filter { $0 == n } },
            { n in locals.filter { $0.caseInsensitiveCompare(n) == .orderedSame } },
            { n in locals.filter { normalised($0) == normalised(n, dropping: account.name) } },
        ]
        for rule in rules {
            let hits = rule(project.name)
            if hits.count > 1 { return nil }
            if let h = hits.first { return h }
        }
        return nil
    }

    static func normalised(_ s: String, dropping prefix: String = "") -> String {
        var t = s.lowercased()
        let p = prefix.lowercased()
        if !p.isEmpty, t.hasPrefix(p) { t.removeFirst(p.count) }
        return t.filter { $0.isLetter || $0.isNumber }
    }
}

/// The due-date shortcuts of the due popover, computed from the board's own `today`, never the device clock.
public enum QuickDue {
    public struct Option: Equatable, Sendable {
        public let label: String
        public let date: String
    }

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    public static func options(today: String) -> [Option] {
        guard let t = parse(today) else { return [] }
        func plus(_ c: Calendar.Component, _ n: Int) -> String { format(calendar.date(byAdding: c, value: n, to: t)!) }
        // Next Monday is always after today: on a Monday it is a week away.
        let toMonday = (9 - calendar.component(.weekday, from: t)) % 7
        return [
            Option(label: "Today", date: today), Option(label: "+1d", date: plus(.day, 1)), Option(label: "+3d", date: plus(.day, 3)),
            Option(label: "Next Monday", date: plus(.day, toMonday == 0 ? 7 : toMonday)),
            Option(label: "+1w", date: plus(.day, 7)), Option(label: "+1m", date: plus(.month, 1)),
        ]
    }

    /// `calendar` is UTC for the shortcuts; a date picker passes the local one so its day is the day the user sees.
    public static func parse(_ s: String, calendar: Calendar? = nil) -> Date? {
        let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        return p.count == 3 ? (calendar ?? Self.calendar).date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
    }

    public static func format(_ d: Date, calendar: Calendar? = nil) -> String {
        let c = (calendar ?? Self.calendar).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// `date` moved by `days` (a selection's "+1d" starts from each item's own date, or today when it has none).
    public static func shifted(_ date: String?, by days: Int, today: String) -> String? {
        guard let d = parse(date ?? today) else { return nil }
        return format(calendar.date(byAdding: .day, value: days, to: d)!)
    }
}
