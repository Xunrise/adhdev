import AppKit
import DashCore
import Observation
import SwiftUI

/// What the board and the list share: the rows, the selection and the actions on them.
@MainActor @Observable
final class TicketsModel {
    var rows: [TicketRow] = []
    var selection: Set<String> = []
    var projects: [String] = []
    /// Keys waiting for the "start them?" answer after a drop on Doing.
    var pendingStart: [String]?
    /// Keys waiting for the delete confirmation.
    var pendingDelete: [String]?
    var showProject = true
    /// The `/` filter.
    var query = ""
    var shown: [TicketRow] { TicketBoard.filter(rows, query: query) }
    let store: BoardStore
    let nav: Navigator

    init(store: BoardStore, nav: Navigator) { self.store = store; self.nav = nav }

    /// The selection when the item is in it, else just that item.
    func targets(_ key: String) -> [String] { TicketBoard.moving(dragged: key, selection: selection) }

    func click(_ key: String) {
        if NSEvent.modifierFlags.contains(.command) || !selection.isEmpty { toggle(key) } else { nav.go(.task("cockpit:\(key)")) }
    }

    func toggle(_ key: String) {
        if selection.contains(key) { selection.remove(key) } else { selection.insert(key) }
    }

    func drop(_ keys: [String], onto status: String) {
        let moving = keys.flatMap { targets($0) }
        let unique = Array(Set(moving)).sorted()
        guard !unique.isEmpty else { return }
        if status == "doing" { pendingStart = unique } else { Task { await store.updateTickets(unique, status: status) } }
    }

    func set(_ keys: [String], status: String) {
        if status == "doing" { pendingStart = keys } else { Task { await store.updateTickets(keys, status: status) } }
    }
    func set(_ keys: [String], priority: Int) { Task { await store.updateTickets(keys, priority: priority) } }
    func move(_ keys: [String], to project: String) { Task { await store.moveTickets(keys, to: project) } }
}

struct TicketsScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @AppStorage("tickets.view") private var mode = "board"
    @State private var model: TicketsModel?
    @State private var scope: String?
    @State private var projects: [String] = []
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmDeleteProject = false
    @State private var unassignedCount = 0

    enum Naming: Identifiable { case create, rename
        var id: Self { self }
    }

    var body: some View {
        Group {
            if let m = model { content(m) } else { Color.clear }
        }
        .onAppear { if model == nil { model = TicketsModel(store: store, nav: nav) } }
    }

    private func content(_ m: TicketsModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header(m)
            ListFilter(query: Bindable(m).query)
            if !m.selection.isEmpty { SelectionBar(model: m) }
            Group {
                if mode == "list" { TicketListView(model: m) } else { TicketBoardView(model: m) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20)
        .task(id: "\(store.board?.rev ?? "")|\(scope ?? "")") {
            m.showProject = scope == nil
            async let p = store.projects()
            let r = await store.tickets(project: scope)
            projects = await p
            m.projects = projects
            if let r { m.rows = r; m.selection.formIntersection(Set(r.map(\.key))) }
        }
        .confirmationDialog("Start \(m.pendingStart?.count ?? 0) ticket\(m.pendingStart?.count == 1 ? "" : "s")?",
                            isPresented: Binding(get: { m.pendingStart != nil }, set: { if !$0 { m.pendingStart = nil } }),
                            titleVisibility: .visible) {
            Button("Start") { if let k = m.pendingStart { Task { await store.updateTickets(k, status: "doing") } }; m.pendingStart = nil }
            Button("Cancel", role: .cancel) { m.pendingStart = nil }
        } message: { Text("They join the bosses in the top bar.") }
        .confirmationDialog("Delete \(m.pendingDelete?.count ?? 0) ticket\(m.pendingDelete?.count == 1 ? "" : "s")?",
                            isPresented: Binding(get: { m.pendingDelete != nil }, set: { if !$0 { m.pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let k = m.pendingDelete { Task { await store.deleteTickets(k) } }; m.pendingDelete = nil }
            Button("Cancel", role: .cancel) { m.pendingDelete = nil }
        } message: { Text("Delete \(m.pendingDelete?.count ?? 0) tickets? This cannot be undone.") }
    }

    private func header(_ m: TicketsModel) -> some View {
        HStack(spacing: 10) {
            Text(skin.cased("Tickets")).font(skin.font(.numeral, 22, .black))
            Menu {
                Button("All projects") { scope = nil }
                Divider()
                ForEach(projects, id: \.self) { p in Button(p) { scope = p } }
            } label: {
                Text(scope ?? "All projects").font(skin.font(.label, 12, .heavy))
            }
            .menuStyle(.borderlessButton).fixedSize()
            if let scope {
                NavButton(label: "Rename…", cased: false) { name = scope; naming = .rename }
                NavButton(label: "Delete…", cased: false) { confirmDeleteProject = true }
            }
            Spacer()
            NavButton(label: "+ Project", cased: false) { name = ""; naming = .create }
            Picker("", selection: $mode) {
                Text("Board").tag("board")
                Text("List").tag("list")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 140)
        }
        .alert(naming == .rename ? "Rename project" : "New project", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button(naming == .rename ? "Rename" : "Create") { submitName() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete project \(scope ?? "")?", isPresented: $confirmDeleteProject, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) {
                guard let p = scope else { return }
                Task { if await store.deleteProject(p) != nil { scope = nil } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its \(m.rows.count) tickets stay, without a project.") }
    }

    private func submitName() {
        let n = name.trimmingCharacters(in: .whitespaces)
        let kind = naming
        naming = nil
        guard !n.isEmpty else { return }
        Task {
            if kind == .rename, let old = scope {
                if await store.renameProject(old, to: n) { scope = n }
            } else if await store.createProject(n) { scope = n }
        }
    }
}

struct SelectionBar: View {
    @Environment(\.skin) private var skin
    let model: TicketsModel
    @State private var picking = false
    @State private var target = ""

    var body: some View {
        let keys = model.selection.sorted()
        HStack(spacing: 10) {
            Text("\(keys.count) selected").font(skin.font(.label, 12, .heavy))
            Menu("Status") {
                ForEach(TicketDetail.statuses, id: \.self) { s in Button(skin.cased(s.capitalized)) { model.set(keys, status: s) } }
            }.menuStyle(.borderlessButton).fixedSize()
            Menu("Priority") {
                ForEach(1...4, id: \.self) { p in Button("P\(p)") { model.set(keys, priority: p) } }
            }.menuStyle(.borderlessButton).fixedSize()
            NavButton(label: "Move to project", cased: false) { target = ""; picking = true }
                .popover(isPresented: $picking) {
                    ProjectPicker(project: $target, allowNew: true).frame(width: 220).padding(10)
                        .onChange(of: target) { _, p in
                            guard !p.isEmpty else { return }
                            picking = false
                            model.move(keys, to: p)
                        }
                }
            NavButton(label: "Delete", cased: false) { model.pendingDelete = keys }
            Spacer()
            NavButton(label: "Clear", cased: false) { model.selection = [] }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.primary.opacity(0.1)))
    }
}
