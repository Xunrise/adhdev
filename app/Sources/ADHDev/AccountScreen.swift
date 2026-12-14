import ADHDevCore
import SwiftUI

/// An account (client) with several projects: title, the most common settings, and a table of its projects.
struct AccountScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let account: String
    @State private var managing = false
    @State private var draft = ManageDraft.empty
    @State private var query = ""
    @State private var selected: String?

    private var acc: Account? { store.board?.accounts.first { $0.name == account } }

    var body: some View {
        Group {
            if let a = acc { content(a) } else {
                planEmpty("Nothing here").frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        .overlay {
            if managing, let a = acc {
                ManageOverlay(title: "\(a.title) · settings", draft: $draft, columns: ManageColumns.account(),
                              onSave: { await store.save($0, account: a.name, project: nil) }, onClose: { managing = false })
            }
        }
        .onAppear { openIfAsked() }
        .onChange(of: nav.manageOnOpen) { openIfAsked() }
    }

    private func openIfAsked() {
        if nav.manageOnOpen, let a = acc { nav.manageOnOpen = false; open(a) }
    }

    private func open(_ a: Account) { draft = .account(a); managing = true }

    private func content(_ a: Account) -> some View {
        let s = a.settings ?? .empty
        let rows = ProjectTable.filter(ProjectTable.summaries(a, today: store.board?.today ?? ""), query: query)
        return VStack(alignment: .leading, spacing: 16) {
            PlanHeader(a.title, sub: "\(a.projects.count) project\(a.projects.count == 1 ? "" : "s") · \(a.counts.open) open") {
                NavButton(label: Skin.wording.manageButton) { open(a) }
            }
            HStack(alignment: .bottom, spacing: 12) {
                SlimText(label: "Description", value: s.description ?? "", placeholder: "What this account is") { v in
                    Task { _ = await store.updateAccount(a.name, ["description": v.isEmpty ? .null : .string(v)]) }
                }.frame(minWidth: 220, maxWidth: 420)
                PalaverMenu(value: s.palaver ?? "") { v in Task { _ = await store.updateAccount(a.name, ["palaver": v.isEmpty ? .null : .string(v)]) } }
                SlimMenu(label: "Due-date edits", options: SettingOptions.dueModes, blank: "Default (write back)", value: s.dueEdits ?? "") { v in
                    Task { _ = await store.updateAccount(a.name, ["due_edits": v.isEmpty ? .null : .string(v)]) }
                }
                Spacer(minLength: 0)
            }
            HStack {
                groupLabel("Projects · \(a.projects.count)")
                Spacer()
            }
            ListFilter(query: $query)
            table(a, rows)
        }
        .planPage()
    }

    private func table(_ a: Account, _ rows: [ProjectSummary]) -> some View {
        let go = { (name: String) in nav.go(.project(a.name, name)) }
        return ScrollView {
            LazyVStack(spacing: 6) {
                header
                if rows.isEmpty {
                    planEmpty(query.isEmpty ? "No projects yet" : "No match").padding(.top, 24)
                }
                ForEach(rows) { r in row(r, color: Skin.account(a.color)).keySelected(selected == r.id).id(r.id).onTapGesture { Sound.press(); go(r.name) } }
            }
        }
        .keyList(rows.map(\.id), selected: $selected, open: go)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
            Text("Description").frame(maxWidth: .infinity, alignment: .leading)
            Text("Linked").frame(width: 110, alignment: .leading)
            Text("Open").frame(width: 44, alignment: .trailing)
            Text("Overdue").frame(width: 56, alignment: .trailing)
            Text("Next due").frame(width: 84, alignment: .trailing)
        }
        .font(Skin.micro).foregroundStyle(Skin.dim).textCase(.uppercase).padding(.horizontal, 12)
    }

    private func row(_ r: ProjectSummary, color: Color) -> some View {
        HStack(spacing: 12) {
            Text(r.name).font(Skin.heading).foregroundStyle(Skin.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(r.description).font(Skin.caption).foregroundStyle(Skin.dim).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(r.linked.joined(separator: " · ")).font(Skin.micro).foregroundStyle(Skin.dim).lineLimit(1).frame(width: 110, alignment: .leading)
            Text("\(r.open)").frame(width: 44, alignment: .trailing)
            Text("\(r.overdue)").foregroundStyle(r.overdue > 0 ? Skin.red : Skin.faint).frame(width: 56, alignment: .trailing)
            Text(r.nextDue ?? "·").foregroundStyle(Skin.dim).frame(width: 84, alignment: .trailing)
        }
        .font(Skin.ui).foregroundStyle(Skin.soft)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .planCard()
        .contentShape(Rectangle())
    }
}
