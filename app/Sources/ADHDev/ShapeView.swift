import ADHDevCore
import Observation
import SwiftUI

/// One Shape session: its own cockpit ticket and Claude chat, ending in a filed task and its units.
@MainActor @Observable
final class ShapeModel {
    var first = ""
    private(set) var key: String?
    private(set) var filed: ShapeFiled?
    private(set) var busy: String?
    private(set) var error: String?
    @ObservationIgnored private let api = API(timeout: 120)

    func reset() { first = ""; key = nil; filed = nil; busy = nil; error = nil }

    func start(project: String, repo: String?) async {
        let text = first.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, busy == nil else { return }
        busy = "starting…"
        defer { busy = nil }
        struct Args: Encodable { let first: String; let project: String; let repo: String? }
        struct Started: Decodable, Sendable { let key: String }
        do {
            key = try await api.tool("shape.start", Args(first: text, project: project, repo: repo), as: Started.self).key
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    /// Files the newest TASK block. With none, asks Claude for it, waits for its turn to end, and tries once more.
    func file(fights: FightStore) async {
        guard let key, busy == nil else { return }
        defer { busy = nil }
        busy = "filing…"
        do {
            filed = try await api.tool("shape.file", ["ticket": key], as: ShapeFiled.self)
            error = nil
        } catch let e as APIError where e.localizedDescription.contains("no TASK block") {
            busy = "asking Claude for the TASK block…"
            await fights.prompt(key, "Write the TASK block now, in exactly the TASK format, from what we have so far.")
            for _ in 0..<300 {
                try? await Task.sleep(for: .seconds(1))
                guard let s = try? await api.session(key), s.state != .working, s.state != .starting, s.state != .needs else { continue }
                break
            }
            busy = "filing…"
            do { filed = try await api.tool("shape.file", ["ticket": key], as: ShapeFiled.self); error = nil } catch { self.error = error.localizedDescription }
        } catch { self.error = error.localizedDescription }
    }
}

/// "＋ Shape": a text field, then the chat, then "File as task", then the filed task and its units.
struct ShapeView: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    let shape: ShapeModel
    let project: String
    let repo: String?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(skin.cased("Shape")).font(skin.font(.title, 18, .bold))
                if let k = shape.key { Text(k).font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.primary) }
                Spacer()
                NavButton(label: "Close", action: close)
            }
            if let e = shape.error { Text(e).font(skin.font(.label, 11)).foregroundColor(skin.ink.danger) }
            if let filed = shape.filed { filedView(filed) } else if let key = shape.key { chat(key) } else { firstMessage }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var firstMessage: some View {
        @Bindable var shape = shape
        return VStack(alignment: .leading, spacing: 10) {
            Text("An idea, a ticket, or just the itch. Shape asks short questions, then proposes a task with a ladder of units.")
                .font(skin.font(.body, 12)).opacity(skin.dim(0.7))
            TextEditor(text: $shape.first).font(skin.font(.body, 13)).scrollContentBackground(.hidden)
                .padding(8).frame(minHeight: 140, maxHeight: 260)
                .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.05)))
            NavButton(label: shape.busy ?? "Start", enabled: !shape.first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && shape.busy == nil) {
                Task { await shape.start(project: project, repo: repo) }
            }
        }
    }

    private func chat(_ key: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView { ClaudePanel(key: key, title: "Shape chat", fightButtons: false) }
            HStack {
                NavButton(label: shape.busy ?? "File as task", enabled: shape.busy == nil) { Task { await shape.file(fights: fights) } }
                Text("Files Claude's latest TASK block as this ticket.").font(skin.font(.label, 11)).opacity(skin.dim(0.6))
            }
        }
    }

    private func filedView(_ f: ShapeFiled) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Filed \(f.ticket)").font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.good)
                Text(f.title).font(skin.font(.title, 20, .bold))
                MarkdownView(blocks: MD.blocks(f.body).map(RBlock.init), size: 12)
                Text(skin.cased("Units")).font(skin.font(.label, 11, .heavy)).opacity(skin.dim(0.6))
                ForEach(f.units) { u in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(u.idx). \(u.title)").font(skin.font(.body, 13, .semibold))
                        Text("red: \(u.checkCmd)").font(skin.font(.label, 11)).opacity(skin.dim(0.7))
                        Text(u.card).font(skin.font(.body, 11)).opacity(skin.dim(0.6))
                    }
                }
                NavButton(label: "Open its workbench") { nav.go(.workbench(f.ticket)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
