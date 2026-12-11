import ADHDevCore
import SwiftUI

/// Status ▸, Priority ▸, Move to ▸, Open and Delete for a card or row; acts on the selection when the item is in it.
private struct TicketMenu: ViewModifier {
    let model: TicketsModel
    let key: String
    func body(content: Content) -> some View {
        content.contextMenu {
            let keys = model.targets(key)
            Menu("Status") { ForEach(TicketDetail.statuses, id: \.self) { s in Button(s.capitalized) { model.set(keys, status: s) } } }
            Menu("Priority") { ForEach(1...4, id: \.self) { p in Button("P\(p)") { model.set(keys, priority: p) } } }
            Menu("Move to") { ForEach(model.projects, id: \.self) { p in Button(p) { model.move(keys, to: p) } } }
            Button("Open") { model.nav.go(.task("adhd:\(key)")) }
            Divider()
            Button("Delete", role: .destructive) { model.pendingDelete = keys }
        }
    }
}

private extension View {
    func ticketMenu(_ m: TicketsModel, _ key: String) -> some View { modifier(TicketMenu(model: m, key: key)) }
}

// MARK: - Board

struct TicketBoardView: View {
    let model: TicketsModel

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(TicketBoard.columns(model.shown), id: \.status) { TicketColumn(model: model, column: $0) }
            }
            .padding(.bottom, 8)
        }
    }
}

private struct TicketColumn: View {
    let model: TicketsModel
    let column: TicketBoard.Column
    @State private var targeted = false
    @State private var expandedDone = false

    private var strip: Bool { column.status == "canceled" && column.count == 0 && !targeted }

    var body: some View {
        Group {
            if strip {
                Text((column.status.capitalized).uppercased()).font(Skin.sans(10, .heavy)).opacity(0.5).fixedSize()
                    .rotationEffect(.degrees(-90)).frame(width: 36, height: 120)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text((column.status.capitalized).uppercased()).font(Skin.sans(11, .heavy))
                        Text("\(column.count)").font(Skin.sans(11)).opacity(0.5)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(column.groups, id: \.cluster) { g in
                                // Unclustered cards get a heading too once any cluster exists, so they don't read as part of it.
                                if let c = g.cluster ?? (column.groups.count > 1 ? ("unclustered").uppercased() : nil) {
                                    Text(c).font(Skin.sans(10, .heavy)).opacity(0.55).padding(.top, 4)
                                }
                                ForEach(visible(g.rows)) { TicketCard(model: model, row: $0) }
                            }
                            if column.status == "done", column.count > TicketBoard.doneShown {
                                Button(expandedDone ? "Show fewer" : "Show \(column.count - TicketBoard.doneShown) older") { expandedDone.toggle() }
                                    .buttonStyle(.plain).font(Skin.sans(11, .heavy)).foregroundColor(Skin.blue)
                            }
                        }
                    }
                }
                .padding(10).frame(width: 230)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12).fill(Skin.ink.opacity(targeted ? 0.12 : 0.05)))
        .dropDestination(for: String.self) { keys, _ in
            keys.first.map { model.drop([$0], onto: column.status) }; return true
        } isTargeted: { targeted = $0 }
        .animation(.easeOut(duration: 0.15), value: strip)
    }

    private func visible(_ rows: [TicketRow]) -> [TicketRow] {
        column.status == "done" && !expandedDone ? Array(rows.prefix(TicketBoard.doneShown)) : rows
    }
}

private struct TicketCard: View {
    let model: TicketsModel
    let row: TicketRow

    var body: some View {
        let on = model.selection.contains(row.key)
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title).font(Skin.sans(12, .medium)).lineLimit(3).multilineTextAlignment(.leading)
            HStack(spacing: 6) {
                Text(row.key).font(Skin.sans(10)).opacity(0.55)
                Text("P\(row.priority)").font(Skin.sans(9, .heavy)).foregroundColor(Skin.priority(row.priority))
                if model.showProject, let p = row.project {
                    Text(p).font(Skin.sans(10)).opacity(0.55).lineLimit(1)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Skin.card.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Skin.blue : Skin.ink.opacity(0.1), lineWidth: on ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { model.click(row.key) }
        .draggable(row.key)
        .ticketMenu(model, row.key)
    }
}

// MARK: - List

struct TicketListView: View {
    let model: TicketsModel
    @State private var open: Set<String> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(TicketBoard.listSections(model.shown), id: \.status) { s in
                    let expanded = !s.collapsible || open.contains(s.status)
                    Button {
                        if s.collapsible { if open.contains(s.status) { open.remove(s.status) } else { open.insert(s.status) } }
                    } label: {
                        HStack(spacing: 6) {
                            if s.collapsible { Image(systemName: expanded ? "chevron.down" : "chevron.right").font(Skin.sans(9)) }
                            Text("\((s.status.capitalized).uppercased()) · \(s.rows.count)").font(Skin.sans(11, .heavy))
                            Spacer()
                        }
                        .opacity(0.7).padding(.top, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expanded { ForEach(s.rows) { TicketListRow(model: model, row: $0) } }
                }
            }
        }
    }
}

private struct TicketListRow: View {
    let model: TicketsModel
    let row: TicketRow

    var body: some View {
        let on = model.selection.contains(row.key)
        HStack(spacing: 10) {
            Image(systemName: on ? "checkmark.square.fill" : "square").foregroundColor(on ? Skin.blue : Skin.ink.opacity(0.5))
                .onTapGesture { model.toggle(row.key) }
            Text("P\(row.priority)").font(Skin.sans(10, .heavy)).foregroundColor(Skin.priority(row.priority)).frame(width: 22, alignment: .leading)
            Text(row.title).font(Skin.sans(12)).lineLimit(1)
            Spacer()
            if model.showProject, let p = row.project { Text(p).font(Skin.sans(10)).opacity(0.55) }
            Text(row.key).font(Skin.sans(10)).opacity(0.55)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Skin.blue.opacity(0.12) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.click(row.key) }
        .ticketMenu(model, row.key)
    }
}
