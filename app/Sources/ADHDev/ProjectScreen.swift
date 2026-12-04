import ADHDevCore
import SwiftUI

/// One board project; `flat` when the account has no other project and the account and the project read as one.
struct ProjectScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let account: String
    let project: String
    let flat: Bool
    @State private var tab = ProjectTab.open
    @State private var query = ""
    @State private var selected: String?
    @State private var selection: Set<String> = []
    @State private var managing = false
    @State private var draft = ManageDraft.empty
    @State private var picking: Picking?

    private enum Picking { case due, importing }

    private var acc: Account? { store.board?.accounts.first { $0.name == account } }
    private var proj: Project? { acc?.projects.first { $0.name == project } }

    var body: some View {
        Group {
            if let a = acc, let p = proj { content(a, p) } else {
                Text("Nothing here").font(skin.font(.label, 12, .heavy)).textCase(skin.caps).opacity(skin.dim(0.35)).frame(maxWidth: .infinity).padding(.top, 80)
            }
        }
        .overlay {
            if managing, let a = acc, let p = proj {
                ManageOverlay(title: "\(flat ? a.title : p.name) · settings", draft: $draft, columns: flat ? ManageColumns.flat() : ManageColumns.project(),
                              extraTitle: "Import as local tasks",
                              onSave: { await store.save($0, account: a.name, project: p.name) }, onClose: { managing = false }) {
                    VStack(alignment: .leading, spacing: 20) {
                        ImportColumn(account: a, project: p)
                        ShipPanel(account: a, project: p)
                    }
                }
            }
        }
        .onAppear { openIfAsked() }
        #if DEBUG
        .task { // ADHDEV_SELECT=n ticks the first n open rows, for snapshots
            guard let n = ProcessInfo.processInfo.environment["ADHDEV_SELECT"].flatMap(Int.init) else { return }
            while proj == nil { try? await Task.sleep(for: .milliseconds(200)) }
            if let p = proj { selection = Set(ProjectTable.items(p, tab: .open).prefix(n).map(\.ref)) }
        }
        #endif
        .onChange(of: nav.manageOnOpen) { openIfAsked() }
        .onChange(of: store.board?.rev) { selection.formIntersection(Set(proj?.items.map(\.ref) ?? [])) }
    }

    private func openIfAsked() {
        if nav.manageOnOpen, let a = acc, let p = proj { nav.manageOnOpen = false; open(a, p) }
    }

    private func open(_ a: Account, _ p: Project) { draft = flat ? .flat(a) : .project(p); managing = true }

    // MARK: Layout

    private func content(_ a: Account, _ p: Project) -> some View {
        let color = skin.account(a.color)
        let mode = Settings.dueEdits(account: a, project: p)
        let shown = ProjectTable.filter(ProjectTable.items(p, tab: tab), query: query)
        return VStack(alignment: .leading, spacing: 14) {
            if !flat {
                Button { nav.go(.client(a.name)) } label: { Text("\(a.title) › \(p.name)").font(skin.font(.label, 11, .heavy)).foregroundColor(color) }
                    .buttonStyle(.plain)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if flat { Circle().fill(color).frame(width: 12, height: 12).glow(color, 6) }
                Text(flat ? a.title : p.name).font(skin.font(.numeral, 24, .black)).lineLimit(1)
                Text("\(ProjectTable.count(p, tab: .open)) open · \(ProjectTable.count(p, tab: .waiting)) blockers").font(skin.font(.label, 12)).opacity(skin.dim(0.55))
                Spacer()
                NavButton(label: skin.wording.manageButton) { open(a, p) }
            }
            slim(a, p, mode: mode)
            HStack(spacing: 8) {
                ForEach(ProjectTab.allCases, id: \.self) { t in
                    Chip(label: "\(t.rawValue) · \(ProjectTable.count(p, tab: t))", on: tab == t, color: color) { tab = t; selected = nil; selection = [] }
                }
                ListFilter(query: $query).frame(maxWidth: 380).padding(.top, -14)
                Spacer()
            }
            list(a, p, shown, color: color, mode: mode)
                .overlay(alignment: .bottom) {
                    if !selection.isEmpty { selectionBar(a, p, mode: mode).padding(.bottom, 12).transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: selection.isEmpty)
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func slim(_ a: Account, _ p: Project, mode: String) -> some View {
        let s = p.settings ?? .empty
        let save = { (k: SettingKey, v: String) in
            Task { _ = await store.updateProject(a.name, p.name, ManageDraft.payload(mode: flat ? .flat : .project, changes: [(k, v)])) }
        }
        return HStack(alignment: .bottom, spacing: 12) {
            SlimText(label: "Description", value: s.description ?? "", placeholder: "What this project is") { save(.description, $0) }
                .frame(minWidth: 220, maxWidth: 420)
            SlimMenu(label: "Status", options: SettingOptions.statuses, blank: "Not set", value: s.status ?? "") { save(.status, $0) }
            PalaverMenu(value: s.palaver ?? "") { save(.palaver, $0) }
            // Nothing to inherit from in flat mode; otherwise an unset value shows what it inherits.
            SlimMenu(label: "Due-date edits", options: SettingOptions.dueModes,
                     blank: flat ? nil : "Inherit · \(SettingOptions.label(Settings.dueEdits(account: a, project: nil), in: SettingOptions.dueModes))",
                     value: flat ? mode : s.dueEdits ?? "") { save(.dueEdits, $0) }
            Spacer(minLength: 0)
        }
    }

    private func list(_ a: Account, _ p: Project, _ items: [Item], color: Color, mode: String) -> some View {
        ScrollView {
            if items.isEmpty {
                Text(query.isEmpty ? "Nothing here" : "No match").font(skin.font(.label, 12, .heavy)).textCase(skin.caps).opacity(skin.dim(0.35))
                    .frame(maxWidth: .infinity).padding(.top, 60)
            }
            LazyVStack(spacing: 6) {
                ForEach(items) { it in
                    ProjectRow(item: it, color: color, mode: mode, checked: selection.contains(it.ref)) {
                        if selection.contains(it.ref) { selection.remove(it.ref) } else { selection.insert(it.ref) }
                    }
                    .keySelected(selected == it.ref).id(it.ref)
                }
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: store.board?.rev)
            Color.clear.frame(height: selection.isEmpty ? 0 : 56) // room to scroll the last row clear of the floating bar
        }
        .keyList(items.map(\.ref), selected: $selected) { nav.go(.task($0)) }
    }

    // MARK: Selection

    private func selectionBar(_ a: Account, _ p: Project, mode: String) -> some View {
        let chosen = p.items.filter { selection.contains($0.ref) }
        let editable = chosen.filter { !$0.isDone && ProjectTable.canEditDue($0, mode: mode) }
        let live = chosen.filter { !$0.isDone }.map(\.ref)
        let importable = ProjectTable.importable(p).map(\.ref).filter(selection.contains)
        let today = store.board?.today ?? ""
        let setDue = { (f: (Item) -> String?) in
            let dues = Dictionary(uniqueKeysWithValues: editable.map { ($0.ref, f($0)) })
            Task {
                if await store.setDues(dues), editable.count < chosen.count { store.report("Local tasks only: \(chosen.count - editable.count) not changed") }
            }
        }
        return SelectionBarShell(floating: true) {
            Text("\(selection.count) selected").font(skin.font(.label, 12, .heavy))
            NavButton(label: "Complete", enabled: !live.isEmpty) { Task { await store.complete(many: live); selection = [] } }
            NavButton(label: "Due +1d", enabled: !editable.isEmpty, cased: false) { setDue { QuickDue.shifted($0.due, by: 1, today: today) } }
            NavButton(label: "Due +1w", enabled: !editable.isEmpty, cased: false) { setDue { QuickDue.shifted($0.due, by: 7, today: today) } }
            NavButton(label: "Due…", enabled: !editable.isEmpty, cased: false) { picking = .due }
                .popover(isPresented: Binding(get: { picking == .due }, set: { if !$0 { picking = nil } })) {
                    DuePopover(current: nil, today: today) { d in picking = nil; setDue { _ in d } }
                }
            NavButton(label: "Import as local", enabled: !importable.isEmpty, cased: false) { picking = .importing }
                .popover(isPresented: Binding(get: { picking == .importing }, set: { if !$0 { picking = nil } })) {
                    ImportControls(account: a, project: p, refs: importable) { picking = nil; selection = [] }.padding(12).frame(width: 240)
                }
            Spacer()
            NavButton(label: "✕", cased: false) { selection = [] }
        }
    }
}

/// A task row: checkbox, title and source line, due chip, and the slide-to-complete control (undo when done).
private struct ProjectRow: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let item: Item
    let color: Color
    let mode: String
    let checked: Bool
    let toggle: () -> Void
    @State private var hover = false

    var body: some View {
        let it = item
        let waiting = it.status == .waiting
        HStack(spacing: 12) {
            Image(systemName: checked ? "checkmark.square.fill" : "square").foregroundColor(checked ? skin.ink.primary : color.opacity(0.7))
                .contentShape(Rectangle()).onTapGesture(perform: toggle)
            VStack(alignment: .leading, spacing: 3) {
                Text(it.title).font(skin.font(.body, 13, .medium)).strikethrough(it.isDone).opacity(it.isDone ? 0.4 : 1).underline(hover, color: color.opacity(0.6))
                HStack(spacing: 8) {
                    Text(it.source).opacity(skin.dim(0.4))
                    if let t = it.ticket, ProjectTable.isExternal(it) { Text("→ \(t)").foregroundColor(skin.ink.good) }
                    if waiting { Label("blocker", systemImage: "hand.raised.fill").foregroundColor(skin.ink.warn) }
                }.font(skin.font(.label, 10))
            }
            .contentShape(Rectangle())
            .onTapGesture { Sound.press(); Sound.relief(); nav.go(.task(it.ref)) }
            Spacer()
            if it.isDone {
                Button("↺ undo") { Task { await store.undo(it.ref) } }.buttonStyle(.plain)
                    .font(skin.font(.label, 10, .semibold)).foregroundColor(skin.ink.ink.opacity(skin.dim(0.7))).opacity(hover ? 1 : 0)
                    .frame(width: Tuning.Check.slot)
            } else {
                DueChip(due: it.due, overdue: it.overdue, enabled: ProjectTable.canEditDue(it, mode: mode)) { d in
                    Task { _ = await store.setDues([it.ref: d]) }
                }
                .frame(width: 104, alignment: .trailing)
                if waiting {
                    Button("Unblocked") { Task { await store.unblock(it.ref) } }.buttonStyle(.plain)
                        .font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.warn).frame(width: Tuning.Check.slot)
                } else {
                    CompleteCheck(color: color) { await store.complete(it.ref) }
                }
            }
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(checked ? skin.ink.primary.opacity(0.08) : skin.ink.ink.opacity(hover ? 0.05 : 0.025)))
        .onHover { hover = $0 }
        .juicyHover(color, lift: 1.008)
        .transition(.asymmetric(insertion: .opacity, removal: .scale(scale: 0.9).combined(with: .opacity)))
    }
}
