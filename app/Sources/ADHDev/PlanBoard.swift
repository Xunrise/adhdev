import ADHDevCore
import SwiftUI

/// The sections of Plan's board. Plan with no task is the board; every screen that came before the shell is one of
/// its sections, so a screen change is a section change and the old `Screen` routes (keys, ⌘K, deep links) still work.
enum PlanSection: CaseIterable {
    case board, tickets, projects, today, focus, prep, history, chat, settings

    var label: String {
        switch self {
        case .board: "Board"
        case .tickets: "Tickets"
        case .projects: "Projects"
        case .today: "Today"
        case .focus: "Focus"
        case .prep: "Prep"
        case .history: "History"
        case .chat: "Chat"
        case .settings: "Settings"
        }
    }

    /// The `g`-prefixed key that goes here (see `Keys`), for the tooltip.
    var key: String? {
        switch self {
        case .board, .chat: nil
        case .tickets: "gt"
        case .projects: "gh"
        case .today: "gd"
        case .focus: "gf"
        case .prep: "gp"
        case .history: "gy"
        case .settings: "gs"
        }
    }

    /// The section a screen belongs to; nil for a screen that is not on the board (a ticket's workbench, a fight).
    init?(_ screen: Screen) {
        switch screen {
        case .workbench(nil): self = .board
        case .tickets, .task: self = .tickets
        case .home, .client, .project: self = .projects
        case .day, .now: self = .today
        case .focus: self = .focus
        case .prep: self = .prep
        case .history: self = .history
        case .chat: self = .chat
        case .settings: self = .settings
        case .workbench, .battle: return nil
        }
    }

    @MainActor func screen(today: String) -> Screen {
        switch self {
        case .board: .workbench(nil)
        case .tickets: .tickets
        case .projects: .home
        case .today: .day(today)
        case .focus: .focus
        case .prep: .prep
        case .history: .history
        case .chat: .chat(nil)
        case .settings: .settings
        }
    }
}

/// Plan with no task: the section strip over the section on screen.
struct PlanBoard: View {
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            PlanStrip(section: PlanSection(nav.screen) ?? .board)
            Rectangle().fill(Skin.line).frame(height: 1)
            content.id(nav.screen).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A single-project account is one entity: its click opens the project.
    @ViewBuilder private func clientScreen(_ name: String) -> some View {
        if let a = store.board?.accounts.first(where: { $0.name == name }), Flat.isSingle(a) {
            ProjectScreen(account: a.name, project: a.projects[0].name, flat: true)
        } else {
            AccountScreen(account: name)
        }
    }

    @ViewBuilder private var content: some View {
        switch nav.screen {
        case .workbench(nil): UnitsBoard()
        case .tickets: TicketsScreen()
        case .task(let ref): TaskScreen(ref: ref)
        case .home: HomeView()
        case .client(let name): clientScreen(name)
        case .project(let a, let p): ProjectScreen(account: a, project: p, flat: false)
        case .day(let d): DayScreen(day: d)
        case .now: ListScreen(sections: store.nowSections, showWhere: true)
        case .focus: FocusPage()
        case .prep: PrepScreen()
        case .history: HistoryScreen()
        case .chat(let id): ChatScreen(fight: id)
        case .settings: SettingsScreen()
        case .workbench, .battle: EmptyView()  // shown by `Shell`
        }
    }
}

/// The strip under the top bar: the sections on the left; on the right where you stand (level, streak, today), the
/// fights running, the round and the focus timer, which the old top bar carried.
struct PlanStrip: View {
    let section: PlanSection
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store

    var body: some View {
        ViewThatFits(in: .horizontal) {
            strip(stats: true)
            strip(stats: false)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Skin.win)
    }

    private func strip(stats: Bool) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 2) {
                ForEach(PlanSection.allCases, id: \.self) { s in
                    Button { nav.go(s.screen(today: store.charts?.today ?? store.board?.today ?? "")) } label: {
                        Text(s.label).font(Skin.caption).foregroundStyle(s == section ? Skin.blue : Skin.dim)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(s == section ? Skin.selection : .clear, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(s.key.map { "\(s.label) (\($0))" } ?? s.label)
                }
            }
            Spacer(minLength: 8)
            if stats, let s = store.board?.stats { StatsLine(stats: s) }
            if let e = store.error { Text(e).font(Skin.caption).foregroundStyle(Skin.red).lineLimit(1) }
            FightCards()
            RoundControls()
            FocusDock()
        }
    }
}

/// Level, XP into it, streak, today's wins and focus blocks, in one quiet line.
private struct StatsLine: View {
    let stats: Stats

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Text((Skin.wording.levelShort).uppercased() + " \(stats.level)").font(Skin.sans(12, .semibold)).foregroundStyle(Skin.soft)
                Capsule().fill(Skin.line).frame(width: 56, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(Skin.blue).frame(width: 56 * stats.levelProgress) }
            }
            Text(Formatting.days(stats.streak) + " streak")
            Text("\(stats.doneToday) today")
            Text("\(stats.focusToday) focus")
        }
        .font(Skin.caption).foregroundStyle(Skin.dim).fixedSize()
    }
}

// MARK: Shared by the sections

/// A section's title: the board's 26 pt bold heading, a quiet line under it, the controls on the right.
struct PlanHeader<Trailing: View>: View {
    let title: String
    var sub: String?
    @ViewBuilder let trailing: Trailing

    init(_ title: String, sub: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title; self.sub = sub; self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(Skin.sans(26, .bold)).foregroundStyle(Skin.ink)
            if let sub { Text(sub).font(Skin.caption).foregroundStyle(Skin.dim) }
            Spacer(minLength: 12)
            trailing
        }
    }
}

extension View {
    /// A section page: centred in the board's column, `width` wide at most, with the board's top spacing.
    func planPage(width: CGFloat = 980) -> some View {
        padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 16)
            .frame(maxWidth: width, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension View {
    /// The same column inside a `ScrollView`: padded, `width` wide at most, centred.
    func planColumn(width: CGFloat = 980) -> some View {
        padding(.horizontal, 24).padding(.top, 32).padding(.bottom, 24)
            .frame(maxWidth: width, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// "Nothing here" and its kin: a caption, never a shouted word.
func planEmpty(_ text: String) -> some View {
    Text(text).font(Skin.caption).foregroundStyle(Skin.dim)
}

/// A group's heading in a list: its name and count in the spaced capitals of `sectionLabel`, in the group's colour.
func groupLabel(_ text: String, color: Color = Skin.dim) -> some View {
    Text(text.uppercased()).font(Skin.micro).tracking(1).foregroundStyle(color)
}

/// A menu in the look of `SmallButton`.
struct MenuButton<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        Menu { content } label: {
            Text(title).font(Skin.sans(11)).foregroundStyle(Skin.soft)
                .padding(.horizontal, 9).frame(height: 24)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Skin.lineStrong, lineWidth: 1))
        }
        .menuStyle(.borderlessButton).fixedSize()
    }
}
