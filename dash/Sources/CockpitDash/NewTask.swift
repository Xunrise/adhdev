import DashCore
import SwiftUI

/// Title, description (`- [ ]` lines become objectives) and a project; creates a cockpit ticket and opens it.
struct NewTaskSheet: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @State private var project = ""
    @State private var title = ""
    @State private var bodyText = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("NEW TASK").font(.system(size: 14, weight: .black, design: .monospaced)).foregroundColor(.cyan)
            TextField("What needs doing?", text: $title).textFieldStyle(.plain).font(.system(size: 18, weight: .bold))
                .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
            Text("DESCRIPTION · use \"- [ ] …\" lines for objectives (they become the boss's HP)")
                .font(.system(size: 9, weight: .heavy, design: .monospaced)).opacity(0.5)
            TextEditor(text: $bodyText).font(.system(size: 12)).scrollContentBackground(.hidden)
                .frame(height: 110).padding(6).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
            Text("PROJECT · \(project)").font(.system(size: 9, weight: .heavy, design: .monospaced)).opacity(0.5)
            ProjectPicker(project: $project)
            HStack {
                NavButton(label: "CANCEL") { nav.composing = false }
                Spacer()
                NavButton(label: busy ? "CREATING…" : "⚡ CREATE", enabled: !title.trimmingCharacters(in: .whitespaces).isEmpty && !project.isEmpty && !busy) {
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
        .padding(20)
        .frame(width: 520)
        .background(Neon.bg)
        .foregroundColor(.white)
    }
}
