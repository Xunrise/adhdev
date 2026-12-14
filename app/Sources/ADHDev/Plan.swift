import ADHDevCore
import SwiftUI

/// A small outlined button; the primary one is tinted blue.
struct SmallButton: View {
    let title: String
    var primary = false
    let action: () -> Void

    init(_ title: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.primary = primary
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(Skin.sans(11)).foregroundStyle(primary ? Skin.blue : Skin.soft)
                .padding(.horizontal, 9).frame(height: 24)
                .background(primary ? Skin.focusTint : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(primary ? Skin.blue : Skin.lineStrong, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A section heading: small, spaced capitals.
func sectionLabel(_ title: String) -> some View {
    Text(title.uppercased()).font(Skin.micro).tracking(1).foregroundStyle(Skin.dim)
}

// MARK: No task: the units board

/// Plan with no task: the tickets you have open, the ones up next, what syncs in from Jira and GitHub, and (until the
/// old screens move into units) a list of those screens.
struct UnitsBoard: View {
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store
    @Environment(WorkspaceStore.self) private var ws
    @State private var selected: String?

    /// Tickets opened in this run, newest first; before any, the recent tickets in progress.
    private var open: [String] {
        let mru = ws.workspace.mru
        let keys = mru.isEmpty ? store.recent.filter { $0.item.status == .doing }.compactMap { $0.item.ref.ticketKey } : mru
        return Array(keys.prefix(Tuning.Shell.switcherLimit))
    }

    /// Open tickets not in `open`: in progress first, then by priority.
    private func upNext(excluding open: [String]) -> [Entry] {
        store.entries.values
            .filter { $0.item.source == "adhd" && ($0.item.status == .doing || $0.item.status == .todo) }
            .filter { !open.contains($0.item.ref.ticketKey ?? "") }
            .sorted { a, b in
                let da = a.item.status == .doing, db = b.item.status == .doing
                if da != db { return da }
                return (a.item.priority ?? 9, a.item.ref) < (b.item.priority ?? 9, b.item.ref)
            }
            .prefix(5).map { $0 }
    }

    /// Jira and GitHub items not yet mirrored as tickets.
    private var synced: [Entry] {
        store.entries.values
            .filter { $0.item.source != "adhd" && $0.item.ticket == nil && !$0.item.isDone }
            .sorted { ($0.item.priority ?? 9, $0.item.ref) < ($1.item.priority ?? 9, $1.item.ref) }
            .prefix(4).map { $0 }
    }

    var body: some View {
        let open = open, next = upNext(excluding: open)
        let keys = open + next.compactMap { $0.item.ref.ticketKey }
        ScrollView {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 18) {
                    Text("What do you want to work on?").font(Skin.sans(26, .bold)).foregroundStyle(Skin.ink)
                    Button { nav.composing = true } label: {
                        Text("Describe it, or paste a Jira or PR link").font(Skin.sans(13)).foregroundStyle(Skin.faint)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(Skin.lineStrong, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    sectionLabel("Open units · ⌥Tab cycles these")
                    if open.isEmpty { Text("Nothing open yet.").font(Skin.caption).foregroundStyle(Skin.dim) }
                    ForEach(open, id: \.self) { key in
                        let u = ShellUnit.of(key, store: store)
                        row(u.source, key, u.title, "\(u.role.label) · \(ws.mode(key).label) · \(ws.workspace.lastFocus(key))", "Resume")
                    }
                    sectionLabel("Up next")
                    if next.isEmpty { Text("No open tickets.").font(Skin.caption).foregroundStyle(Skin.dim) }
                    ForEach(next) { e in
                        let key = e.item.ref.ticketKey ?? e.item.ref
                        row(ShellUnit.of(key, store: store).source, key, e.item.title, "\(e.project) · \(e.item.status == .doing ? "in progress" : "not started")", "Start")
                    }
                    Text("A unit is a Jira ticket, a pull request, a task of your own, or nothing at all. Each keeps its own Plan, Code and Review.")
                        .font(Skin.caption).foregroundStyle(Skin.dim).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 640, alignment: .leading)
                VStack(alignment: .leading, spacing: 14) {
                    sectionLabel("From Jira and GitHub")
                    if synced.isEmpty { Text("Nothing waiting.").font(Skin.caption).foregroundStyle(Skin.dim) }
                    ForEach(synced) { e in
                        Button { nav.go(.task(e.item.ref)) } label: { syncedRow(e) }.buttonStyle(.plain)
                    }
                    Text("Synced, not required.").font(Skin.micro).foregroundStyle(Skin.dim)
                    sectionLabel("Screens").padding(.top, 10)
                    screens
                }
                .frame(width: 300, alignment: .leading)
            }
            .padding(.top, 40)
            .frame(maxWidth: .infinity)
        }
        .keyList(keys, selected: $selected) { nav.go(.workbench($0)) }
    }

    private func row(_ s: ShellUnit.Source, _ key: String, _ title: String, _ sub: String, _ action: String) -> some View {
        HStack(spacing: 12) {
            SourceBadge(source: s)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(key).font(Skin.sans(12, .semibold)).foregroundStyle(Skin.soft)
                    Text(title).font(Skin.sans(13, .semibold)).foregroundStyle(Skin.ink).lineLimit(1)
                }
                Text(sub).font(Skin.caption).foregroundStyle(Skin.dim).lineLimit(1)
            }
            Spacer()
            SmallButton(action, primary: action == "Resume") { nav.go(.workbench(key)) }
        }
        .padding(12)
        .background(Skin.card, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(Skin.line, lineWidth: 1))
        .id(key)
        .keySelected(selected == key, radius: Skin.radiusLg)
    }

    private func syncedRow(_ e: Entry) -> some View {
        let source = ShellUnit.Source(item: e.item.source)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                SourceBadge(source: source)
                Text(e.item.ref.split(separator: ":").last.map(String.init) ?? e.item.ref).font(Skin.sans(11.5, .semibold)).foregroundStyle(Skin.soft)
            }
            Text(e.item.title).font(Skin.sans(12.5)).foregroundStyle(Skin.ink).multilineTextAlignment(.leading)
            Text("\(e.item.source == "jira" ? "Jira" : "GitHub") · \(e.project)").font(Skin.micro).foregroundStyle(Skin.dim)
        }
    }

    /// The screens from before the shell, until story 10 moves them into units.
    private var screens: some View {
        let list: [(String, Screen)] = [
            ("Home", .home), ("Tickets", .tickets), ("Now", .now), ("Today", .day(store.board?.today ?? "")),
            ("Focus", .focus), ("Prep", .prep), ("History", .history), ("Chat", .chat(nil)), ("Settings", .settings),
        ]
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(list, id: \.0) { name, screen in
                Button { nav.go(screen) } label: { Text(name).font(Skin.ui).foregroundStyle(Skin.soft) }.buttonStyle(.plain)
            }
        }
    }
}

// MARK: Plan on a task

/// Plan on a ticket: shaping with Claude on the left, the ticket's card in the middle, and where it shows up later.
struct PlanTaskView: View {
    let ticket: String
    let model: WorkbenchModel
    let ladder: LadderModel
    let shape: ShapeModel
    /// Opens Code, at a file when one is given.
    let code: (String?) -> Void
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store

    /// The unit tests' files, the first unfinished unit's first.
    private var startAt: [String] {
        var files: [String] = []
        let units = ladder.units.filter { $0.status != .passing } + ladder.units.filter { $0.status == .passing }
        for f in units.map(\.testFile) where !files.contains(f) { files.append(f) }
        if files.isEmpty, !model.openPath.isEmpty { files = [model.openPath] }
        return Array(files.prefix(3))
    }

    var body: some View {
        let unit = ShellUnit.of(ticket, store: store)
        HStack(alignment: .top, spacing: 28) {
            ShapeView(shape: shape, project: model.project ?? model.repoName, repo: model.repoName)
                .frame(width: 340)

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) { SourceBadge(source: unit.source); Text(ticket).font(Skin.sans(12, .semibold)).foregroundStyle(Skin.soft) }
                Text(model.title ?? unit.title).font(Skin.sans(20, .bold)).foregroundStyle(Skin.ink)
                field("Goal") {
                    let goal = (model.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(goal.isEmpty ? "No goal written yet." : goal).font(Skin.sans(13)).foregroundStyle(goal.isEmpty ? Skin.faint : Skin.ink)
                        .lineLimit(6).fixedSize(horizontal: false, vertical: true)
                }
                field("Done when") {
                    if ladder.units.isEmpty { Text("No units yet: Shape files them with the task.").font(Skin.sans(12.5)).foregroundStyle(Skin.faint) }
                    ForEach(ladder.units) { u in
                        HStack(spacing: 6) {
                            Text("●").font(Skin.sans(9)).foregroundStyle(color(u.status))
                            Text(u.runnable ? u.testName : u.title).font(u.runnable ? Skin.mono(11.5) : Skin.sans(12.5)).foregroundStyle(Skin.ink).lineLimit(1)
                        }
                    }
                    if !ladder.units.isEmpty {
                        Text("\(ladder.units.filter { $0.status == .passing }.count) of \(ladder.units.count) green").font(Skin.micro).foregroundStyle(Skin.dim)
                    }
                }
                if !startAt.isEmpty {
                    field("Start at") {
                        HStack(spacing: 8) {
                            ForEach(startAt, id: \.self) { file in
                                Button { code(file) } label: {
                                    Text((file as NSString).lastPathComponent).font(Skin.mono(11)).foregroundStyle(Skin.blue)
                                        .padding(.horizontal, 8).frame(height: 24)
                                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Skin.lineStrong, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    SmallButton("Start now  ⌘↵", primary: true) { code(nil) }
                    SmallButton("Plan for later") { nav.go(.workbench(nil)) }
                    Spacer()
                }
            }
            .padding(20)
            .frame(width: 520, alignment: .leading)
            .background(Skin.card, in: RoundedRectangle(cornerRadius: Skin.radiusXl))
            .overlay(RoundedRectangle(cornerRadius: Skin.radiusXl).stroke(Skin.lineStrong, lineWidth: 1))

            VStack(alignment: .leading, spacing: 14) {
                sectionLabel("Where this shows up")
                whereRow("Code", "\(startAt.first.map { ($0 as NSString).lastPathComponent } ?? "The ticket's repo") first. ⌘R runs the current unit's test, ⌘L shows the ladder.")
                whereRow("Review", "The same editor, kept at its own place.")
                whereRow("Claude", "A Shape session files its task with a ladder of units.")
            }
            .frame(width: 260, alignment: .leading)
        }
        .padding(.top, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func color(_ s: LadderUnit.Status) -> Color {
        switch s {
        case .passing: Skin.green
        case .failing, .stopped: Skin.red
        default: Skin.dim
        }
    }

    private func field<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) { sectionLabel(title); content() }
    }

    private func whereRow(_ mode: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(mode).font(Skin.sans(12, .semibold)).foregroundStyle(Skin.ink)
            Text(text).font(Skin.sans(12)).foregroundStyle(Skin.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
}
