import ADHDevCore
import SwiftUI

/// "into ‹project›" and "⇣ Import N": mirrors `refs` as local tickets. The target is the board project's remembered
/// one, else the closest name match, else none; import stays off until there is one.
struct ImportControls: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let account: Account
    let project: Project
    let refs: [String]
    var onDone: () -> Void = {}
    @State private var target = ""
    @State private var picking = false
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavButton(label: target.isEmpty ? "into …" : "into \(target)", cased: false) { picking = true }
                .popover(isPresented: $picking) {
                    ProjectPicker(project: $target, pickFirst: false).frame(width: 220).padding(10)
                        .onChange(of: target) { _, p in if !p.isEmpty { picking = false } }
                }
            NavButton(label: "⇣ Import \(refs.count)", enabled: !refs.isEmpty && !target.isEmpty && !importing, cased: false) {
                importing = true
                Task {
                    if await store.importItems(refs, account: account.name, project: project.name, saved: project.settings?.importTarget, into: target) != nil { onDone() }
                    importing = false
                }
            }
            if target.isEmpty { Text("Pick the local project to import into.").font(skin.font(.label, 10)).opacity(skin.dim(0.5)) }
        }
        .task(id: project.name) { target = await store.localProject(account: account, project: project) ?? "" }
    }
}

extension BoardStore {
    /// The local project a board project imports into: its remembered one, else the closest name match.
    func localProject(account: Account, project: Project) async -> String? {
        if let t = project.settings?.importTarget { return t }
        return ImportTarget.suggest(project: project, account: account, locals: await projects())
    }
}

/// How the linked local project ships: Local merge or Pull request, and the command run after a ship.
struct ShipPanel: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let account: Account
    let project: Project
    @State private var local: String?
    @State private var info: ProjectInfo?
    @State private var mode = "local"
    @State private var after = ""
    @State private var loaded = false

    private struct SetShip: Encodable, Sendable { let project: String; let shipMode: String; let afterShip: String
        enum CodingKeys: String, CodingKey { case project, shipMode = "ship_mode", afterShip = "after_ship" } }

    var body: some View {
        let w = skin.wording
        VStack(alignment: .leading, spacing: 8) {
            Text(w.shipTitle).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.55))
            if let info, local != nil {
                Text([info.repoPath, info.defaultBranch].compactMap { $0 }.joined(separator: " · ")).font(skin.font(.code, 10)).opacity(skin.dim(0.6)).lineLimit(2)
                HStack(spacing: 6) {
                    Chip(label: w.shipLocal, on: mode == "local", color: skin.ink.primary) { mode = "local"; save() }
                    Chip(label: w.shipPR, on: mode == "pr", color: skin.ink.primary) { mode = "pr"; save() }
                }
                Text(w.afterShip).font(skin.font(.label, 10)).opacity(skin.dim(0.6))
                TextField("make install", text: $after).textFieldStyle(.plain).font(skin.font(.code, 11)).onSubmit(save)
                    .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
                if after != (info.afterShip ?? "") { NavButton(label: "Save", cased: false, action: save) }
            } else if loaded {
                Text("Pick the local project to import into first.").font(skin.font(.label, 10)).opacity(skin.dim(0.5))
            }
        }
        .task(id: project.name) {
            local = await store.localProject(account: account, project: project)
            info = await store.call("project.list", as: [ProjectInfo].self)?.first { $0.name == local }
            mode = info?.shipMode ?? "local"
            after = info?.afterShip ?? ""
            loaded = true
        }
    }

    private func save() {
        guard let local else { return }
        Task {
            if await store.call("project.set_ship", SetShip(project: local, shipMode: mode, afterShip: after), as: ProjectInfo.self) != nil {
                info = await store.call("project.list", as: [ProjectInfo].self)?.first { $0.name == local } ?? info
            }
        }
    }
}

/// The Manage overlay's import column: the open items that are not local yet, with checkboxes.
struct ImportColumn: View {
    @Environment(\.skin) private var skin
    let account: Account
    let project: Project
    @State private var picked: Set<String> = []

    var body: some View {
        let items = ProjectTable.importable(project)
        let refs = items.map(\.ref).filter(picked.contains)
        VStack(alignment: .leading, spacing: 10) {
            if items.isEmpty {
                Text("Nothing to import").font(skin.font(.label, 11)).opacity(skin.dim(0.5))
            } else {
                Button(refs.count == items.count ? "Select none" : "Select all") { picked = refs.count == items.count ? [] : Set(items.map(\.ref)) }
                    .buttonStyle(.plain).font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary)
                ScrollView {
                    // Not lazy: inside the overlay's own scroll view a lazy stack mis-sizes and clips the first row.
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { i in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: picked.contains(i.ref) ? "checkmark.square.fill" : "square").foregroundColor(skin.ink.primary)
                                Text(i.title).font(skin.font(.body, 12)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if picked.contains(i.ref) { picked.remove(i.ref) } else { picked.insert(i.ref) } }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 200)
            }
            ImportControls(account: account, project: project, refs: refs) { picked = [] }
        }
    }
}
