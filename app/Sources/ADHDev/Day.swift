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

    /// The Now list is the same section as the day: this switch goes between them.
    private var nowBinding: Binding<Bool> { Binding(get: { false }, set: { if $0 { nav.go(.now) } }) }

    var body: some View {
        if let c = store.charts {
            let t = c.totals(day)
            let isToday = day == c.today
            let entries = c.timeline(day)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PlanHeader(isToday ? "Today" : title(day)) {
                        NavButton(label: "‹") { nav.go(.day(c.shift(day, by: -1))) }
                        NavButton(label: "›", enabled: !isToday) { nav.go(.day(c.shift(day, by: 1))) }
                        PillToggle(options: [(false, "Day"), (true, "Now")], selection: nowBinding)
                    }
                    HStack(spacing: 12) {
                        Tile(title: Skin.wording.xp, value: "\(t.xp)", sub: "earned this day", color: Skin.blue)
                        Tile(title: "Done", value: "\(t.done)", sub: "items closed", color: Skin.purple)
                        Tile(title: "Focus", value: "\(t.focusMinutes)m", sub: "\(t.blocks) blocks", color: Skin.green)
                    }
                    Panel(Skin.wording.xpByHourDay) {
                        HourChart(series: c.hourSeries(day), nowHour: isToday ? Calendar.current.component(.hour, from: Date()) : nil)
                    }
                    Panel("Timeline") {
                        if entries.isEmpty {
                            planEmpty(isToday ? "Nothing yet. Check something off." : "A quiet day.").padding(.vertical, 12)
                        }
                        LazyVStack(spacing: 8) {
                            ForEach(entries) { e in TimelineRow(entry: e).keySelected(selected == String(e.id)).id(String(e.id)) }
                        }
                    }
                }
                .planColumn(width: 860)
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
        let (word, color): (String, Color) = switch entry.kind {
        case "focus": ("Focus", Skin.green)
        case "round": ("Round", Skin.purple)
        case "prep": ("Prep", Skin.amber)
        case "quick": ("Quick", Skin.purple)
        default: ("Done", Skin.blue)
        }
        let name = target.flatMap { store.entries[$0]?.item.title } ?? (entry.title.contains(":") ? entry.ref : entry.title)
        let row = HStack(spacing: 12) {
            Text(entry.at.formatted(date: .omitted, time: .shortened)).font(Skin.micro).foregroundStyle(Skin.dim).frame(width: 56, alignment: .leading)
            Text(word).font(Skin.sans(10, .bold)).tracking(0.4).foregroundStyle(color)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: Skin.radiusXs).stroke(color, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Skin.sans(13, .semibold)).foregroundStyle(Skin.ink).lineLimit(1)
                if let m = entry.minutes { Text("\(m) min focus block").font(Skin.micro).foregroundStyle(Skin.dim) }
            }
            Spacer()
            Text("+" + Skin.wording.xpAmount(entry.xp)).font(Skin.sans(12, .semibold)).foregroundStyle(color)
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .planCard()
        .contentShape(Rectangle())
        if let target {
            Button { nav.go(.task(target)) } label: { row }.buttonStyle(.plain)
        } else {
            row
        }
    }
}

/// Where you stand and how you got here: the numbers, the activity grid, the charts, then every active day with its XP.
struct HistoryScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var selected: String?

    var body: some View {
        if let s = store.board?.stats, let c = store.charts {
            let top = Double(c.maxDayXP)
            let today = c.today
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PlanHeader("History", sub: "\(c.activeDays.count) active days")
                    HStack(spacing: 12) {
                        LevelTile(stats: s)
                        Tile(title: "Streak", value: Formatting.days(s.streak), sub: "best \(Formatting.days(s.bestStreak))", color: Skin.amber) { nav.go(.day(today)) }
                        Tile(title: Skin.wording.xpToday, value: "\(s.xpToday)", sub: "\(s.doneToday) done", color: Skin.blue) { nav.go(.day(today)) }
                        TimelineView(.everyMinute) { ctx in
                            Tile(title: Skin.wording.xpPerHour, value: "\(c.xpPerHour(xpToday: s.xpToday, now: ctx.date))", sub: "since first win today", color: Skin.purple) { nav.go(.day(today)) }
                        }
                        Tile(title: "Focus", value: "\(c.focusMinutesToday)m", sub: "\(c.focusBlocksToday) blocks today", color: Skin.green) { nav.go(.day(today)) }
                    }
                    Panel("Activity") { ActivityGrid(aggregates: c) { nav.go(.day($0)) } }
                    HStack(alignment: .top, spacing: 12) {
                        Panel(Skin.wording.xpByHourToday) { HourChart(series: c.hourSeries(today), nowHour: Calendar.current.component(.hour, from: Date())) }
                        Panel("Focus minutes · 14 days") { DayChart(series: c.focusSeries, color: Skin.green, unit: "min", area: false) }
                    }
                    HStack(alignment: .top, spacing: 12) {
                        Panel(Skin.wording.xp30Days) { DayChart(series: c.xpSeries, color: Skin.blue, unit: Skin.wording.xp, area: true) }
                        Panel("Clients") { ClientChart(bars: c.clients) { nav.go(.client($0)) } }
                    }
                    Panel("Active days") {
                        if c.activeDays.isEmpty { planEmpty("No active days yet.") }
                        LazyVStack(spacing: 8) {
                            ForEach(c.activeDays, id: \.self) { d in
                                let t = c.totals(d)
                                HistoryRow(day: d, totals: t, fraction: Double(t.xp) / top) { nav.go(.day(d)) }.keySelected(selected == d).id(d)
                            }
                        }
                    }
                }
                .planColumn(width: 1100)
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
        Button(action: open) {
            HStack(spacing: 14) {
                Text(Formatting.day(day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day)
                    .font(Skin.sans(12, .semibold)).foregroundStyle(Skin.ink).frame(width: 120, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Skin.line)
                        Capsule().fill(Skin.blue).frame(width: max(6, g.size.width * fraction))
                    }
                }.frame(height: 6)
                Text(Skin.wording.xpAmount(totals.xp)).font(Skin.sans(12, .semibold)).foregroundStyle(Skin.ink).frame(width: 64, alignment: .trailing)
                Text("\(totals.done) done · \(totals.focusMinutes)m").font(Skin.micro).foregroundStyle(Skin.dim).frame(width: 110, alignment: .trailing)
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .planCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
