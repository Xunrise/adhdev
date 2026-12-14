import ADHDevCore
import SwiftUI

private func title(_ day: String) -> String {
    Formatting.day(day)?.formatted(.dateTime.weekday(.wide).day().month(.wide)) ?? day
}

/// One day: totals, XP by hour against the 14 days before, and a timeline of what happened.
struct DayScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let day: String
    @State private var selected: String?

    var body: some View {
        if let c = store.charts {
            let t = c.totals(day)
            let isToday = day == c.today
            let entries = c.timeline(day)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        NavButton(label: "← Home") { nav.go(.home) }
                        Spacer()
                        NavButton(label: "‹") { nav.go(.day(c.shift(day, by: -1))) }
                        Text(isToday ? "Today" : title(day)).font(Skin.mono(22, .black)).textCase(.uppercase).frame(minWidth: 320)
                        NavButton(label: "›", enabled: !isToday) { nav.go(.day(c.shift(day, by: 1))) }
                        Spacer()
                        NavButton(label: "History →") { nav.go(.history) }
                    }
                    HStack(spacing: 14) {
                        Tile(icon: "bolt.fill", title: Skin.wording.xp, value: "\(t.xp)", sub: "earned this day", color: Skin.blue)
                        Tile(icon: "checkmark.circle.fill", title: "Done", value: "\(t.done)", sub: "items closed", color: Skin.purple)
                        Tile(icon: "timer", title: "Focus", value: "\(t.focusMinutes)m", sub: "\(t.blocks) blocks", color: Skin.green)
                    }
                    Panel(Skin.wording.xpByHourDay) {
                        HourChart(series: c.hourSeries(day), nowHour: isToday ? Calendar.current.component(.hour, from: Date()) : nil)
                    }
                    Panel("Timeline") {
                        if entries.isEmpty {
                            Text(isToday ? "Nothing yet. Check something off." : "A quiet day.")
                                .font(Skin.sans(12)).opacity(0.5).padding(.vertical, 20)
                        }
                        LazyVStack(spacing: 6) {
                            ForEach(entries) { e in TimelineRow(entry: e).keySelected(selected == String(e.id)).id(String(e.id)) }
                        }
                    }
                }
                .padding(20)
            }
            .keyList(entries.filter { TimelineRow.target(of: $0, in: store) != nil }.map { String($0.id) }, selected: $selected) { id in
                if let e = entries.first(where: { String($0.id) == id }), let t = TimelineRow.target(of: e, in: store) { nav.go(.task(t)) }
            }
        }
    }
}

private struct TimelineRow: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let entry: ChartAggregates.TimelineEntry

    /// The board item the row is about, when it is still listed (items older than the board window are not).
    static func target(of entry: ChartAggregates.TimelineEntry, in store: BoardStore) -> String? {
        switch entry.kind {
        case "item", "quick": store.entries[entry.ref] != nil ? entry.ref : nil
        case "focus": store.entries[entry.title] != nil ? entry.title : nil
        default: nil
        }
    }

    private var target: String? { Self.target(of: entry, in: store) }

    var body: some View {
        let (icon, color): (String, Color) = switch entry.kind {
        case "focus": ("timer", Skin.green)
        case "round": ("flag.checkered", Skin.purple)
        case "prep": ("list.bullet.clipboard", Skin.amber)
        case "quick": ("bolt.fill", Skin.purple)
        default: ("checkmark.circle.fill", Skin.blue)
        }
        let name = target.flatMap { store.entries[$0]?.item.title } ?? (entry.title.contains(":") ? entry.ref : entry.title)
        let row = HStack(spacing: 12) {
            Text(entry.at.formatted(date: .omitted, time: .shortened)).font(Skin.sans(11)).opacity(0.5).frame(width: 56, alignment: .leading)
            Image(systemName: icon).foregroundColor(color).glow(color, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Skin.sans(13, .medium)).lineLimit(1)
                if let m = entry.minutes { Text("\(m) min focus block").font(Skin.sans(10)).opacity(0.5) }
            }
            Spacer()
            Text("+" + Skin.wording.xpAmount(entry.xp)).font(Skin.sans(12, .heavy)).foregroundColor(color)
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
    @State private var selected: String?

    var body: some View {
        if let s = store.board?.stats, let c = store.charts {
            let top = Double(c.maxDayXP)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        NavButton(label: "← Home") { nav.go(.home) }
                        Spacer()
                        Text("History").font(Skin.mono(22, .black)).textCase(.uppercase)
                        Spacer()
                        NavButton(label: "Today →") { nav.go(.day(c.today)) }
                    }
                    HStack(spacing: 14) {
                        LevelTile(stats: s)
                        Tile(icon: "bolt.fill", title: Skin.wording.totalXp, value: "\(s.xp)", sub: "\(c.activeDays.count) active days", color: Skin.blue)
                        Tile(icon: "flame.fill", title: "Streak", value: Formatting.days(s.streak), sub: "best \(Formatting.days(s.bestStreak))", color: Skin.amber)
                    }
                    Panel("Active days") {
                        LazyVStack(spacing: 6) {
                            ForEach(c.activeDays, id: \.self) { d in
                                let t = c.totals(d)
                                HistoryRow(day: d, totals: t, fraction: Double(t.xp) / top) { nav.go(.day(d)) }.keySelected(selected == d).id(d)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .keyList(c.activeDays, selected: $selected) { nav.go(.day($0)) }
        }
    }
}

private struct HistoryRow: View {
    let day: String
    let totals: ChartAggregates.DayTotals
    let fraction: Double
    let open: () -> Void

    var body: some View {
        JuicyButton(color: Skin.blue, lift: 1.01, radius: 10, action: open) {
            HStack(spacing: 14) {
                Text(Formatting.day(day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day)
                    .font(Skin.sans(12, .semibold)).frame(width: 120, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Skin.ink.opacity(0.06))
                        Capsule().fill(LinearGradient(colors: [Skin.blue, Skin.purple], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, g.size.width * fraction)).glow(Skin.blue, 5)
                    }
                }.frame(height: 8)
                Text(Skin.wording.xpAmount(totals.xp)).font(Skin.sans(12, .heavy)).frame(width: 64, alignment: .trailing)
                Text("\(totals.done) done · \(totals.focusMinutes)m").font(Skin.sans(10)).opacity(0.5).frame(width: 110, alignment: .trailing)
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Skin.ink.opacity(0.03)))
            .contentShape(Rectangle())
        }
    }
}
