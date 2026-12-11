import ADHDevCore
import SwiftUI

/// NOW (`showWhere`: rows name their client and project) and per-client lists. Sections come precomputed from
/// the store, once per board rev.
struct ListScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let sections: [ListSection]
    let showWhere: Bool
    @State private var selected: String?
    @State private var query = ""

    var body: some View {
        let sections = Lists.filter(self.sections, query: query)
        VStack(spacing: 0) {
            PlanHeader("Now") {
                PillToggle(options: [(false, "Day"), (true, "Now")], selection: Binding(get: { true }, set: { if !$0 { nav.go(.day(store.charts?.today ?? store.board?.today ?? "")) } }))
            }
            .padding(.horizontal, 24).padding(.top, 32).frame(maxWidth: 860)
            ListFilter(query: $query).padding(.horizontal, 24).frame(maxWidth: 860)
            list(sections)
        }
        .frame(maxWidth: .infinity)
    }

    private func list(_ sections: [ListSection]) -> some View {
        ScrollView {
            if sections.isEmpty {
                planEmpty(query.isEmpty ? "Nothing here" : "No match").frame(maxWidth: .infinity).padding(.top, 60)
            }
            // headers and rows are siblings of one lazy stack, so only the rows on screen are built
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(sections) { s in
                    groupLabel("\(s.title) · \(s.entries.count)", color: color(s)).padding(.leading, 4).padding(.top, 16)
                    ForEach(s.entries) { e in ItemRow(entry: e, showWhere: showWhere).keySelected(selected == e.id).id(e.id) }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
            .frame(maxWidth: 860).frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.2), value: store.board?.rev)
        }
        .keyList(sections.flatMap(\.entries).map(\.id), selected: $selected) { nav.go(.task($0)) }
    }

    private func color(_ s: ListSection) -> Color {
        switch s.kind {
        case .overdue: Skin.red
        case .dueThisWeek: Skin.blue
        case .waiting: Skin.amber
        case .project: Skin.account(store.hex(account: s.entries.first?.account ?? ""))
        }
    }
}

/// One list row: title (opens the task view), due, and the one-click check. Done rows are dimmed and
/// offer undo on hover.
struct ItemRow: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let entry: Entry
    let showWhere: Bool
    @State private var hover = false

    var body: some View {
        let it = entry.item
        let color = Skin.account(store.hex(account: entry.account))
        let waiting = it.status == .waiting
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(waiting ? Skin.amber : color).frame(width: 3).opacity(it.isDone ? 0.3 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(it.title).font(Skin.sans(13, .semibold)).foregroundStyle(it.isDone ? Skin.faint : Skin.ink).strikethrough(it.isDone)
                    .underline(hover, color: color)
                HStack(spacing: 8) {
                    if showWhere { Text("\(store.title(account: entry.account)) · \(entry.project)").foregroundStyle(color) }
                    if let d = it.due { Text("due \(d)").foregroundStyle(it.overdue ? Skin.red : Skin.dim) }
                    if waiting { Text("blocker").foregroundStyle(Skin.amber) }
                    Text(it.source).foregroundStyle(Skin.faint)
                }.font(Skin.micro)
            }
            .contentShape(Rectangle())
            .onTapGesture { nav.go(.task(it.ref)) }
            Spacer()
            if it.isDone {
                HStack {
                    Image(systemName: "checkmark").foregroundStyle(Skin.faint)
                    Button("↺ undo") { Task { await store.undo(it.ref) } }.buttonStyle(.plain)
                        .font(Skin.micro).foregroundStyle(Skin.soft)
                        .opacity(hover ? 1 : 0)
                }.frame(width: Tuning.Check.slot)
            } else {
                if waiting {
                    Button("Unblocked") { Task { await store.unblock(it.ref) } }.buttonStyle(.plain)
                        .font(Skin.micro).foregroundStyle(Skin.amber).frame(width: Tuning.Check.slot)
                } else {
                    CompleteCheck(color: color) { await store.complete(it.ref) }
                }
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 12)
        .planCard(selected: false)
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(hover ? Skin.lineStrong : .clear, lineWidth: 1))
        .onHover { hover = $0 }
        .transition(.opacity)
    }
}
