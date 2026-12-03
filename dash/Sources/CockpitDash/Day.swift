import DashCore
import SwiftUI

private func title(_ day: String) -> String {
    Formatting.day(day)?.formatted(.dateTime.weekday(.wide).day().month(.wide)) ?? day
}

/// One day: totals, XP by hour against the 14 days before, and a timeline of what happened.
struct DayScreen: View {
    @Environment(\.skin) private var skin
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
                        Text(isToday ? "Today" : title(day)).font(skin.font(.numeral, 22, .black)).textCase(skin.caps).frame(minWidth: 320)
                        NavButton(label: "›", enabled: !isToday) { nav.go(.day(c.shift(day, by: 1))) }
                        Spacer()
                        NavButton(label: "History →") { nav.go(.history) }
                    }
                    HStack(spacing: 14) {
                        Tile(icon: "bolt.fill", title: skin.wording.xp, value: "\(t.xp)", sub: "earned this day", color: skin.ink.primary)
                        Tile(icon: "checkmark.circle.fill", title: "Done", value: "\(t.done)", sub: "items closed", color: skin.ink.xp)
                        Tile(icon: "timer", title: "Focus", value: "\(t.focusMinutes)m", sub: "\(t.blocks) blocks", color: skin.ink.good)
                    }
                    Panel(skin.wording.xpByHourDay) {
                        HourChart(series: c.hourSeries(day), nowHour: isToday ? Calendar.current.component(.hour, from: Date()) : nil)
                    }
                    Panel("Timeline") {
                        if entries.isEmpty {
                            Text(isToday ? "Nothing yet. Slide something to done." : "A quiet day.")
                                .font(skin.font(.label, 12)).opacity(skin.dim(0.5)).padding(.vertical, 20)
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
    @Environment(\.skin) private var skin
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
        case "focus": ("timer", skin.ink.good)
        case "round": ("flag.checkered", skin.ink.xp)
        case "prep": ("list.bullet.clipboard", skin.ink.warn)
        case "quick": ("bolt.fill", skin.ink.xp)
        default: ("checkmark.circle.fill", skin.ink.primary)
        }
        let name = target.flatMap { store.entries[$0]?.item.title } ?? (entry.title.contains(":") ? entry.ref : entry.title)
        let row = HStack(spacing: 12) {
            Text(entry.at.formatted(date: .omitted, time: .shortened)).font(skin.font(.label, 11)).opacity(skin.dim(0.5)).frame(width: 56, alignment: .leading)
            Image(systemName: icon).foregroundColor(color).glow(color, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(skin.font(.body, 13, .medium)).lineLimit(1)
                if let m = entry.minutes { Text("\(m) min focus block").font(skin.font(.label, 10)).opacity(skin.dim(0.5)) }
            }
            Spacer()
            Text("+" + skin.wording.xpAmount(entry.xp)).font(skin.font(.label, 12, .heavy)).foregroundColor(color)
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(color.opacity(0.06)))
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
    @Environment(\.skin) private var skin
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
                        Text("History").font(skin.font(.numeral, 22, .black)).textCase(skin.caps)
                        Spacer()
                        NavButton(label: "Today →") { nav.go(.day(c.today)) }
                    }
                    HStack(spacing: 14) {
                        LevelTile(stats: s)
                        Tile(icon: "bolt.fill", title: skin.wording.totalXp, value: "\(s.xp)", sub: "\(c.activeDays.count) active days", color: skin.ink.primary)
                        Tile(icon: "flame.fill", title: "Streak", value: Formatting.days(s.streak), sub: "best \(Formatting.days(s.bestStreak))", color: skin.ink.heat)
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
    @Environment(\.skin) private var skin
    let day: String
    let totals: ChartAggregates.DayTotals
    let fraction: Double
    let open: () -> Void

    var body: some View {
        JuicyButton(color: skin.ink.primary, lift: 1.01, radius: 10, action: open) {
            HStack(spacing: 14) {
                Text(Formatting.day(day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day)
                    .font(skin.font(.label, 12, .semibold)).frame(width: 120, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(skin.ink.ink.opacity(0.06))
                        Capsule().fill(LinearGradient(colors: [skin.ink.primary, skin.ink.xp], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(6, g.size.width * fraction)).glow(skin.ink.primary, 5)
                    }
                }.frame(height: 8)
                Text(skin.wording.xpAmount(totals.xp)).font(skin.font(.label, 12, .heavy)).frame(width: 64, alignment: .trailing)
                Text("\(totals.done) done · \(totals.focusMinutes)m").font(skin.font(.label, 10)).opacity(skin.dim(0.5)).frame(width: 110, alignment: .trailing)
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(0.03)))
            .contentShape(Rectangle())
        }
    }
}
