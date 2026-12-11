import ADHDevCore
import SwiftUI

/// NOW (`showWhere`: rows name their client and project) and per-client lists. Sections come precomputed from
/// the store, once per board rev.
struct ListScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let sections: [ListSection]
    let showWhere: Bool
    @State private var selected: String?
    @State private var query = ""

    var body: some View {
        let sections = Lists.filter(self.sections, query: query)
        VStack(spacing: 0) {
            ListFilter(query: $query).padding(.horizontal, 20)
            list(sections)
        }
    }

    private func list(_ sections: [ListSection]) -> some View {
        ScrollView {
            if sections.isEmpty {
                Text(query.isEmpty ? "Nothing here" : "No match").font(skin.font(.label, 12, .heavy)).textCase(skin.caps).opacity(skin.dim(0.35))
                    .frame(maxWidth: .infinity).padding(.top, 80)
            }
            // headers and rows are siblings of one lazy stack, so only the rows on screen are built
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(sections) { s in
                    Text("\(skin.id == .cozy ? s.plain : s.title) · \(s.entries.count)").font(skin.font(.label, 11, .heavy))
                        .foregroundColor(color(s)).padding(.leading, 4).padding(.top, 16)
                    ForEach(s.entries) { e in ItemRow(entry: e, showWhere: showWhere).keySelected(selected == e.id).id(e.id) }
                }
            }
            .padding(20)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: store.board?.rev)
        }
        .keyList(sections.flatMap(\.entries).map(\.id), selected: $selected) { nav.go(.task($0)) }
    }

    private func color(_ s: ListSection) -> Color {
        switch s.kind {
        case .overdue: skin.ink.danger
        case .dueThisWeek: skin.ink.primary
        case .waiting: skin.ink.warn
        case .project: skin.account(store.hex(account: s.entries.first?.account ?? ""))
        }
    }
}

/// One list row: title (opens the task view), due, and the one-click check. Done rows are dimmed and
/// offer undo on hover.
struct ItemRow: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let entry: Entry
    let showWhere: Bool
    @State private var hover = false

    var body: some View {
        let it = entry.item
        let color = skin.account(store.hex(account: entry.account))
        let waiting = it.status == .waiting
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: skin.r(2)).fill(waiting ? skin.ink.warn : color).frame(width: 3).opacity(it.isDone ? 0.3 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(it.title).font(skin.font(.body, 13, .medium)).strikethrough(it.isDone).opacity(it.isDone ? 0.4 : 1)
                    .underline(hover, color: color.opacity(0.6))
                HStack(spacing: 8) {
                    if showWhere { Text("\(store.title(account: entry.account)) · \(entry.project)").foregroundColor(color.opacity(0.8)) }
                    if let d = it.due { Text("due \(d)").foregroundColor(it.overdue ? skin.ink.danger : skin.ink.ink.opacity(skin.dim(0.5))) }
                    if waiting { Label("blocker", systemImage: "hand.raised.fill").foregroundColor(skin.ink.warn) }
                    Text(it.source).opacity(skin.dim(0.3))
                }.font(skin.font(.label, 10))
            }
            .contentShape(Rectangle())
            .onTapGesture { Sound.press(); Sound.relief(); nav.go(.task(it.ref)) }
            Spacer()
            if it.isDone {
                HStack {
                    Image(systemName: "checkmark").foregroundColor(color.opacity(0.6))
                    Button("↺ undo") { Task { await store.undo(it.ref) } }.buttonStyle(.plain)
                        .font(skin.font(.label, 10, .semibold)).foregroundColor(skin.ink.ink.opacity(skin.dim(0.7)))
                        .opacity(hover ? 1 : 0)
                }.frame(width: Tuning.Check.slot)
            } else {
                if waiting {
                    Button("Unblocked") { Task { await store.unblock(it.ref) } }.buttonStyle(.plain)
                        .font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.warn).frame(width: Tuning.Check.slot)
                } else {
                    CompleteCheck(color: color) { await store.complete(it.ref) }
                }
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(hover ? 0.05 : 0.025)))
        .onHover { hover = $0 }
        .juicyHover(color, lift: 1.008)
        .transition(.asymmetric(insertion: .opacity, removal: .scale(scale: 0.9).combined(with: .opacity)))
    }
}
