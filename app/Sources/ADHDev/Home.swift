import ADHDevCore
import SwiftUI

/// Landing page: tiles, activity grid, charts and open project cards. Every number comes from the board's
/// precomputed `ChartAggregates`.
struct HomeView: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var selected: String?
    @State private var looseEnds: LooseEnds?

    var body: some View {
        if let s = store.board?.stats, let c = store.charts {
            let today = c.today
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        LevelTile(stats: s) { nav.go(.history) }
                        Tile(icon: "flame.fill", title: "Streak", value: Formatting.days(s.streak), sub: "best \(Formatting.days(s.bestStreak))", color: skin.ink.heat) { nav.go(.history) }
                        Tile(icon: "bolt.fill", title: skin.wording.xpToday, value: "\(s.xpToday)", sub: "\(s.doneToday) done", color: skin.ink.primary) { nav.go(.day(today)) }
                        TimelineView(.everyMinute) { ctx in
                            Tile(icon: "gauge.with.dots.needle.67percent", title: skin.wording.xpPerHour, value: "\(c.xpPerHour(xpToday: s.xpToday, now: ctx.date))",
                                 sub: "since first win today", color: skin.ink.xp) { nav.go(.day(today)) }
                        }
                        Tile(icon: "timer", title: "Focus", value: "\(c.focusMinutesToday)m", sub: "\(c.focusBlocksToday) blocks today", color: skin.ink.good) { nav.go(.day(today)) }
                    }
                    Panel("Activity") { ActivityGrid(aggregates: c) { nav.go(.day($0)) } }
                    HStack(alignment: .top, spacing: 14) {
                        Panel(skin.wording.xpByHourToday) { HourChart(series: c.hourSeries(today), nowHour: Calendar.current.component(.hour, from: Date())) }
                        Panel("Focus minutes · 14 days") { DayChart(series: c.focusSeries, color: skin.ink.good, unit: "min", area: false) }
                    }
                    HStack(alignment: .top, spacing: 14) {
                        Panel(skin.wording.xp30Days) { DayChart(series: c.xpSeries, color: skin.ink.xp, unit: skin.wording.xp, area: true) }
                        Panel("Clients") { ClientChart(bars: c.clients) { nav.go(.client($0)) } }
                    }
                    LooseEndsCard(ends: $looseEnds)
                    Panel("Open projects") {
                        if c.projects.isEmpty { Text("Nothing open.").font(skin.font(.label, 12)).opacity(skin.dim(0.5)) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                            ForEach(c.projects) { p in
                                ProjectCardView(card: p, color: skin.account(store.hex(account: p.account))) { nav.go(.client(p.account)) }
                                    .keySelected(selected == p.id, radius: 12).id(p.id)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .task(id: store.board?.rev ?? "") { looseEnds = await store.call("project.loose_ends", as: LooseEnds.self) }
            .keyList(c.projects.map(\.id), selected: $selected) { id in
                if let p = c.projects.first(where: { $0.id == id }) { nav.go(.client(p.account)) }
            }
        } else {
            Text("Loading").font(skin.font(.label, 12, .heavy)).textCase(skin.caps).opacity(skin.dim(0.35)).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Level ring with the XP still needed for the next level.
struct LevelTile: View {
    @Environment(\.skin) private var skin
    let stats: Stats
    var action: (() -> Void)?

    var body: some View {
        if let action { JuicyButton(color: skin.ink.xp, radius: 14, action: action) { card } } else { card }
    }

    private var card: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(skin.ink.ink.opacity(0.08), lineWidth: 8)
                Circle().trim(from: 0, to: stats.levelProgress)
                    .stroke(AngularGradient(colors: [skin.ink.primary, skin.ink.xp, skin.ink.hp, skin.ink.primary], center: .center), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90)).glow(skin.ink.xp, 8)
                    .animation(.spring(response: 0.8, dampingFraction: 0.6), value: stats.levelProgress)
                Text("\(stats.level)").font(skin.font(.numeral, 26, .black))
                    .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: stats.level)
            }.frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(skin.wording.level).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.6)).lineLimit(1).minimumScaleFactor(0.7)
                Text(skin.wording.xpAmount(stats.xp)).font(skin.font(.label, 16, .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: stats.xp)
                Text("\(max(0, stats.xpNext - stats.xpInto)) to next").font(skin.font(.label, 10)).opacity(skin.dim(0.5)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.ink.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(skin.ink.xp.opacity(0.35))))
        .contentShape(RoundedRectangle(cornerRadius: skin.r(14)))
    }
}

// MARK: - Activity grid (GitHub-style, fills the panel width)

struct ActivityGrid: View {
    let aggregates: ChartAggregates
    let open: (String) -> Void
    private let cell: CGFloat = 13, gap: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            let weeks = max(1, Int((g.size.width + gap) / (cell + gap)))
            let columns = aggregates.grid(weeks: weeks)
            let top = Double(aggregates.maxDayXP)
            HStack(alignment: .top, spacing: gap) {
                ForEach(columns.indices, id: \.self) { w in
                    VStack(spacing: gap) {
                        ForEach(columns[w], id: \.day) { c in
                            GridCell(cell: c, k: Double(c.xp) / top, isToday: c.day == aggregates.today) { open(c.day) }
                        }
                    }
                }
            }
        }
        .frame(height: 7 * cell + 6 * gap)
    }
}

/// Days with XP are full buttons; empty past days still open their (quiet) Day view; the future is inert.
private struct GridCell: View {
    @Environment(\.skin) private var skin
    let cell: ChartAggregates.Cell
    let k: Double
    let isToday: Bool
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        if cell.future {
            Color.clear.frame(width: 13, height: 13)
        } else {
            // a year of cells: a plain tap target, not a JuicyButton with its overlay layers per cell
            square.scaleEffect(hover && cell.xp > 0 ? 1.4 : 1).animation(.spring(response: 0.25, dampingFraction: 0.6), value: hover)
                .onTapGesture { Sound.click(); Haptics.tap(); open() }
        }
    }

    private var square: some View {
        RoundedRectangle(cornerRadius: skin.r(3))
            .fill(cell.xp == 0 ? skin.ink.ink.opacity(hover ? 0.25 : 0.05) : skin.ink.primary.opacity(0.25 + 0.75 * k))
            .overlay(RoundedRectangle(cornerRadius: skin.r(3)).stroke(isToday || hover ? skin.ink.ink.opacity(0.9) : .clear, lineWidth: 1))
            .glow(skin.ink.primary.opacity(0.9), k > 0.6 ? 5 : 0)  // radius 0 skips the blur
            .frame(width: 13, height: 13)
            .contentShape(Rectangle())
            .onHover { h in hover = h; if h { Haptics.align() }; if h, cell.xp == 0 { Sound.hover(0) } }
            .help("\(cell.day) · " + skin.wording.xpAmount(cell.xp))
    }
}

struct ProjectCardView: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let card: ChartAggregates.ProjectCard
    let color: Color
    let open: () -> Void

    var body: some View {
        JuicyButton(color: color, lift: 1.05, radius: 12, action: open) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(color.opacity(0.15), lineWidth: 5)
                    Circle().trim(from: 0, to: card.progress).stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90)).glow(color, 3)
                    Text("\(Int(card.progress * 100))%").font(skin.font(.label, 10, .bold))
                }.frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.project).font(skin.font(.body, 12, .semibold)).lineLimit(1)
                    Text(store.title(account: card.account)).font(skin.font(.label, 10)).foregroundColor(color)
                    HStack(spacing: 8) {
                        Text("\(card.open) open")
                        if card.late > 0 { Text("\(card.late) late").foregroundColor(skin.ink.danger) }
                        Text("\(card.done) done").opacity(skin.dim(0.5))
                    }.font(skin.font(.label, 10))
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: skin.r(12)).fill(color.opacity(0.06)).overlay(RoundedRectangle(cornerRadius: skin.r(12)).stroke(color.opacity(0.2))))
            .contentShape(RoundedRectangle(cornerRadius: skin.r(12)))
        }
    }
}
