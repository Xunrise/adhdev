import DashCore
import SwiftUI

private func title(_ day: String) -> String {
    Formatting.day(day)?.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased() ?? day
}

/// One day: totals, XP by hour against the 14 days before, and a timeline of what happened.
struct DayScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let day: String

    var body: some View {
        if let c = store.charts {
            let t = c.totals(day)
            let isToday = day == c.today
            let entries = c.timeline(day)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        NavButton(label: "← HOME") { nav.go(.home) }
                        Spacer()
                        NavButton(label: "‹") { nav.go(.day(c.shift(day, by: -1))) }
                        Text(isToday ? "TODAY" : title(day)).font(.system(size: 22, weight: .black, design: .monospaced)).frame(minWidth: 320)
                        NavButton(label: "›", enabled: !isToday) { nav.go(.day(c.shift(day, by: 1))) }
                        Spacer()
                        NavButton(label: "HISTORY →") { nav.go(.history) }
                    }
                    HStack(spacing: 14) {
                        Tile(icon: "bolt.fill", title: "XP", value: "\(t.xp)", sub: "earned this day", color: .cyan)
                        Tile(icon: "checkmark.circle.fill", title: "DONE", value: "\(t.done)", sub: "items closed", color: .purple)
                        Tile(icon: "timer", title: "FOCUS", value: "\(t.focusMinutes)m", sub: "\(t.blocks) blocks", color: .green)
                    }
                    Panel("XP BY HOUR · VS 14 DAYS BEFORE") {
                        HourChart(series: c.hourSeries(day), nowHour: isToday ? Calendar.current.component(.hour, from: Date()) : nil)
                    }
                    Panel("TIMELINE") {
                        if entries.isEmpty {
                            Text(isToday ? "Nothing yet. Slide something to done." : "A quiet day.")
                                .font(.system(size: 12, design: .monospaced)).opacity(0.5).padding(.vertical, 20)
                        }
                        LazyVStack(spacing: 6) { ForEach(entries) { TimelineRow(entry: $0) } }
                    }
                }
                .padding(20)
            }
        }
    }
}

private struct TimelineRow: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let entry: ChartAggregates.TimelineEntry

    /// The board item the row is about, when it is still listed (items older than the board window are not).
    private var target: String? {
        switch entry.kind {
        case "item": store.entries[entry.ref] != nil ? entry.ref : nil
        case "focus": store.entries[entry.title] != nil ? entry.title : nil
        default: nil
        }
    }

    var body: some View {
        let (icon, color): (String, Color) = switch entry.kind {
        case "focus": ("timer", .green)
        case "round": ("flag.checkered", .purple)
        case "prep": ("list.bullet.clipboard", Neon.amber)
        default: ("checkmark.circle.fill", .cyan)
        }
        let name = target.flatMap { store.entries[$0]?.item.title } ?? (entry.title.contains(":") ? entry.ref : entry.title)
        let row = HStack(spacing: 12) {
            Text(entry.at.formatted(date: .omitted, time: .shortened)).font(.system(size: 11, design: .monospaced)).opacity(0.5).frame(width: 56, alignment: .leading)
            Image(systemName: icon).foregroundColor(color).shadow(color: color, radius: 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let m = entry.minutes { Text("\(m) min focus block").font(.system(size: 10, design: .monospaced)).opacity(0.5) }
            }
            Spacer()
            Text("+\(entry.xp) XP").font(.system(size: 12, weight: .heavy, design: .monospaced)).foregroundColor(color)
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.06)))
        .contentShape(Rectangle())
        if let target {
            JuicyButton(color: color, lift: 1.01, radius: 10, action: { nav.go(.task(target)) }) { row }
        } else {
            row
        }
    }
}

/// Level, total XP, streak and every active day with an XP bar; a row opens that day.
struct HistoryScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav

    var body: some View {
        if let s = store.board?.stats, let c = store.charts {
            let top = Double(c.maxDayXP)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        NavButton(label: "← HOME") { nav.go(.home) }
                        Spacer()
                        Text("HISTORY").font(.system(size: 22, weight: .black, design: .monospaced))
                        Spacer()
                        NavButton(label: "TODAY →") { nav.go(.day(c.today)) }
                    }
                    HStack(spacing: 14) {
                        LevelTile(stats: s)
                        Tile(icon: "bolt.fill", title: "TOTAL XP", value: "\(s.xp)", sub: "\(c.activeDays.count) active days", color: .cyan)
                        Tile(icon: "flame.fill", title: "STREAK", value: Formatting.days(s.streak), sub: "best \(Formatting.days(s.bestStreak))", color: .orange)
                    }
                    Panel("ACTIVE DAYS") {
                        LazyVStack(spacing: 6) {
                            ForEach(c.activeDays, id: \.self) { d in
                                let t = c.totals(d)
                                HistoryRow(day: d, totals: t, fraction: Double(t.xp) / top) { nav.go(.day(d)) }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
    }
}

private struct HistoryRow: View {
    let day: String
    let totals: ChartAggregates.DayTotals
    let fraction: Double
    let open: () -> Void

    var body: some View {
        JuicyButton(color: .cyan, lift: 1.01, radius: 10, action: open) {
            HStack(spacing: 14) {
                Text(Formatting.day(day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 120, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.06))
                        Capsule().fill(LinearGradient(colors: [.cyan, .purple], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, g.size.width * fraction)).shadow(color: .cyan, radius: 5)
                    }
                }.frame(height: 8)
                Text("\(totals.xp) XP").font(.system(size: 12, weight: .heavy, design: .monospaced)).frame(width: 64, alignment: .trailing)
                Text("\(totals.done) done · \(totals.focusMinutes)m").font(.system(size: 10, design: .monospaced)).opacity(0.5).frame(width: 110, alignment: .trailing)
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.03)))
            .contentShape(Rectangle())
        }
    }
}
