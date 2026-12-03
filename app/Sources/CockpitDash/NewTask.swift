import DashCore
import SwiftUI

/// Title, description (`- [ ]` lines become objectives) and a project; creates a cockpit ticket and opens it.
struct NewTaskSheet: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var project = ""
    @State private var title = ""
    @State private var bodyText = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New task").font(skin.font(.label, 14, .black)).textCase(skin.caps).foregroundColor(skin.ink.primary)
            TextField("What needs doing?", text: $title).textFieldStyle(.plain).font(skin.font(.title, 18, .bold))
                .padding(10).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
            Text(skin.cased("Description") + " · " + skin.wording.objectivesHint)
                .font(skin.font(.label, 9, .heavy)).opacity(skin.dim(0.5))
            TextEditor(text: $bodyText).font(skin.font(.body, 12)).scrollContentBackground(.hidden)
                .frame(height: 110).padding(6).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
            Text(skin.cased("Project") + " · \(project)").font(skin.font(.label, 9, .heavy)).opacity(skin.dim(0.5))
            ProjectPicker(project: $project, pickFirst: nav.composeAccount == nil)
            HStack {
                NavButton(label: "Cancel") { nav.composing = false }
                Spacer()
                NavButton(label: busy ? "Creating…" : "⚡ Create", enabled: !title.trimmingCharacters(in: .whitespaces).isEmpty && !project.isEmpty && !busy) {
                    busy = true
                    Task {
                        if let key = await store.create(project: project, title: title.trimmingCharacters(in: .whitespaces), body: bodyText) {
                            nav.composing = false
                            nav.go(.task("cockpit:\(key)"))
                        }
                        busy = false
                    }
                }
            }
        }
        .task {
            // Opened from an account: its default repo, else a local project named like it, when there is one.
            guard let name = nav.composeAccount else { return }
            let a = store.board?.accounts.first { $0.name == name }
            let locals = await store.projects()
            project = a?.settings?.defaultRepo.flatMap { locals.contains($0) ? $0 : nil } ?? locals.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? ""
        }
        .onDisappear { nav.composeAccount = nil }
        .padding(20)
        .frame(width: 520)
        .background(skin.ink.bg)
        .foregroundColor(skin.ink.ink)
    }
}
