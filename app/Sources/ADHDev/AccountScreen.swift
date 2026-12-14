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
                Text("Nothing here").font(Skin.sans(12, .heavy)).textCase(.uppercase).opacity(0.35).frame(maxWidth: .infinity).padding(.top, 80)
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
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Circle().fill(Skin.account(a.color)).frame(width: 12, height: 12).glow(Skin.account(a.color), 6)
                Text(a.title).font(Skin.mono(24, .black))
                Text("\(a.projects.count) project\(a.projects.count == 1 ? "" : "s") · \(a.counts.open) open").font(Skin.sans(12)).opacity(0.55)
                Spacer()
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
                Text("Projects · \(a.projects.count)").font(Skin.sans(11, .heavy)).textCase(.uppercase).opacity(0.6)
                Spacer()
            }
            ListFilter(query: $query).padding(.top, -14)
            table(a, rows)
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func table(_ a: Account, _ rows: [ProjectSummary]) -> some View {
        let go = { (name: String) in nav.go(.project(a.name, name)) }
        return ScrollView {
            LazyVStack(spacing: 6) {
                header
                if rows.isEmpty {
                    Text(query.isEmpty ? "No projects yet" : "No match").font(Skin.sans(12, .heavy)).textCase(.uppercase).opacity(0.35).padding(.top, 40)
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
        .font(Skin.sans(10, .heavy)).textCase(.uppercase).opacity(0.45).padding(.horizontal, 12)
    }

    private func row(_ r: ProjectSummary, color: Color) -> some View {
        HStack(spacing: 12) {
            Text(r.name).font(Skin.sans(13, .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(r.description).font(Skin.sans(12)).opacity(0.6).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(r.linked.joined(separator: " · ")).font(Skin.sans(10)).opacity(0.6).lineLimit(1).frame(width: 110, alignment: .leading)
            Text("\(r.open)").frame(width: 44, alignment: .trailing)
            Text("\(r.overdue)").foregroundColor(r.overdue > 0 ? Skin.red : Skin.ink).opacity(r.overdue > 0 ? 1 : 0.4).frame(width: 56, alignment: .trailing)
            Text(r.nextDue ?? "·").opacity(0.6).frame(width: 84, alignment: .trailing)
        }
        .font(Skin.sans(12))
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.ink.opacity(0.03)))
        .contentShape(Rectangle())
        .juicyHover(color, lift: 1.006)
    }
}
