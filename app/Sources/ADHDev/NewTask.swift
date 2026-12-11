import ADHDevCore
import SwiftUI

/// A prompt and, optionally, a project: the daemon files the ticket, names it and opens a fight on it.
struct NewTaskSheet: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    @State private var project = ""
    @State private var prompt = ""
    @State private var picking = false
    @State private var busy = false

    private var ready: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New task").font(skin.font(.label, 14, .black)).textCase(skin.caps).foregroundColor(skin.ink.primary)
            TextEditor(text: $prompt).font(skin.font(.body, 14)).scrollContentBackground(.hidden)
                .frame(height: 160).padding(6).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
            HStack(spacing: 6) {
                Button { picking = true } label: {
                    Label(project.isEmpty ? "No project" : project, systemImage: "folder").font(skin.font(.label, 11, .heavy))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(skin.ink.ink.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $picking) {
                    ProjectPicker(project: $project, pickFirst: false).padding(10).frame(width: 280, height: 300)
                        .onChange(of: project) { _, _ in picking = false }
                }
                if !project.isEmpty {
                    Button { project = "" } label: { Text("×").font(skin.font(.label, 13, .heavy)).padding(.horizontal, 4) }.buttonStyle(.plain)
                }
                Spacer()
            }
            HStack {
                Spacer()
                NavButton(label: "Cancel") { nav.composing = false }
                NavButton(label: busy ? "Starting…" : "⚔ Fight ⌘⏎", enabled: ready, action: send)
            }
        }
        .background { Button("", action: send).keyboardShortcut(.return, modifiers: .command).opacity(0).allowsHitTesting(false) }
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

    private func send() {
        guard ready else { return }
        busy = true
        Task {
            if let fight = await fights.startTask(prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), project: project.isEmpty ? nil : project) {
                nav.composing = false
                nav.go(.battle(fight))
            }
            busy = false
        }
    }
}
