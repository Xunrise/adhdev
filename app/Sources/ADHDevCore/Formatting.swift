import Foundation

public enum Formatting {
    /// `mm:ss`, clamped at zero.
    public static func mmss(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// The daemon's ISO timestamps, with or without fractional seconds.
    public static func timestamp(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// A `YYYY-MM-DD` day as local midnight.
    public static func day(_ s: String, calendar: Calendar = .current) -> Date? {
        let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// "12m", "5h", "3d": how long ago `iso` was.
    public static func age(_ iso: String, now: Date = Date()) -> String {
        guard let d = timestamp(iso) else { return iso }
        let m = max(0, Int(now.timeIntervalSince(d) / 60))
        return m < 60 ? "\(m)m" : m < 1440 ? "\(m / 60)h" : "\(m / 1440)d"
    }

    /// "now", "12m", "5h", "3d": how long ago `date` was.
    public static func age(_ date: Date, now: Date = Date()) -> String {
        let m = max(0, Int(now.timeIntervalSince(date) / 60))
        return m < 1 ? "now" : m < 60 ? "\(m)m" : m < 1440 ? "\(m / 60)h" : "\(m / 1440)d"
    }

    /// "3d" style streak label.
    public static func days(_ n: Int) -> String { "\(n)d" }
}
