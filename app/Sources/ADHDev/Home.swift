import ADHDevCore
import SwiftUI

/// The Projects section's landing: the loose ends to tidy and a card per open project; a card opens its account.
/// (The numbers and charts that used to sit above it are on the History section.)
struct HomeView: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var selected: String?
    @State private var looseEnds: LooseEnds?

    var body: some View {
        if let c = store.charts {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PlanHeader("Projects", sub: "\(c.projects.count) open")
                    LooseEndsCard(ends: $looseEnds)
                    if c.projects.isEmpty { planEmpty("Nothing open.") }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12)], spacing: 12) {
                        ForEach(c.projects) { p in
                            ProjectCardView(card: p, color: Skin.account(store.hex(account: p.account))) { nav.go(.client(p.account)) }
                                .keySelected(selected == p.id, radius: Skin.radiusLg).id(p.id)
                        }
                    }
                }
                .planColumn()
            }
            .task(id: store.board?.rev ?? "") { looseEnds = await store.call("project.loose_ends", as: LooseEnds.self) }
            .keyList(c.projects.map(\.id), selected: $selected) { id in
                if let p = c.projects.first(where: { $0.id == id }) { nav.go(.client(p.account)) }
            }
        } else {
            planEmpty("Loading").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Level ring with the XP still needed for the next level.
struct LevelTile: View {
    let stats: Stats
    var action: (() -> Void)?

    var body: some View {
        if let action { Button(action: action) { card }.buttonStyle(.plain) } else { card }
    }

    private var card: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Skin.line, lineWidth: 5)
                Circle().trim(from: 0, to: stats.levelProgress)
                    .stroke(Skin.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(stats.level)").font(Skin.sans(20, .bold)).foregroundStyle(Skin.ink)
            }.frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(Skin.wording.level.uppercased()).font(Skin.micro).tracking(1).foregroundStyle(Skin.dim).lineLimit(1)
                Text(Skin.wording.xpAmount(stats.xp)).font(Skin.sans(16, .bold)).foregroundStyle(Skin.ink).lineLimit(1).minimumScaleFactor(0.6)
                Text("\(max(0, stats.xpNext - stats.xpInto)) to next").font(Skin.micro).foregroundStyle(Skin.dim).lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .planCard()
        .contentShape(RoundedRectangle(cornerRadius: Skin.radiusLg))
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
            square.onTapGesture { open() }
        }
    }

    private var square: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(cell.xp == 0 ? (hover ? Skin.lineStrong : Skin.line) : Skin.blue.opacity(0.25 + 0.75 * k))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(isToday || hover ? Skin.ink : .clear, lineWidth: 1))
            .frame(width: 13, height: 13)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .help("\(cell.day) · " + Skin.wording.xpAmount(cell.xp))
    }
}

struct ProjectCardView: View {
    @Environment(BoardStore.self) private var store
    let card: ChartAggregates.ProjectCard
    let color: Color
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Skin.line, lineWidth: 4)
                    Circle().trim(from: 0, to: card.progress).stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(card.progress * 100))%").font(Skin.sans(10, .semibold)).foregroundStyle(Skin.soft)
                }.frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.project).font(Skin.heading).foregroundStyle(Skin.ink).lineLimit(1)
                    Text(store.title(account: card.account)).font(Skin.micro).foregroundStyle(color)
                    HStack(spacing: 8) {
                        Text("\(card.open) open")
                        if card.late > 0 { Text("\(card.late) late").foregroundStyle(Skin.red) }
                        Text("\(card.done) done").foregroundStyle(Skin.faint)
                    }.font(Skin.micro).foregroundStyle(Skin.dim)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .planCard()
            .contentShape(RoundedRectangle(cornerRadius: Skin.radiusLg))
        }
        .buttonStyle(.plain)
    }
}
