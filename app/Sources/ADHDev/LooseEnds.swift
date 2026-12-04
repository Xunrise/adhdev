import ADHDevCore
import SwiftUI

/// Home: worktrees and branches left behind, and tickets in doing without a session. Hidden when there are none.
struct LooseEndsCard: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    /// Loaded by the Home screen (a view that shows nothing never runs its own task); it shows the card only when non-empty.
    @Binding var ends: LooseEnds?
    @State private var asking: LooseEnds.Row?

    var body: some View {
        if let e = ends, !e.isEmpty { card(e) }
    }

    private func load() async { ends = await store.call("project.loose_ends", as: LooseEnds.self) }

    private func card(_ e: LooseEnds) -> some View {
        let w = skin.wording, count = e.unmerged.count + e.merged.count + e.doing.count
        let scanned = Formatting.timestamp(e.scanned)?.formatted(date: .omitted, time: .shortened) ?? e.scanned
        return Panel("\(w.looseEnds) · \(count) · scanned \(scanned)") {
            group(w.looseGroups[0], e.unmerged, "unmerged") { row in
                // A branch with work on it is asked about first.
                asking = row
            }
            group(w.looseGroups[1], e.merged, "merged") { row in Task { await clean(row, force: false) } }
            if !e.doing.isEmpty {
                Text(w.looseGroups[2]).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.warn)
                ForEach(e.doing, id: \.key) { d in
                    line(icon: "moon.zzz", name: d.key, detail: d.title, age: Formatting.age(d.since), does: "moves it back to todo; the session stays resumable") {
                        Task { await store.update(.init(key: d.key, status: "todo")); await load() }
                    }
                }
            }
        }
        .confirmationDialog("Remove \(asking?.branch ?? "")?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { row in
            Button("\(skin.wording.cleanUp) · lose \(row.loss)", role: .destructive) { Task { await clean(row, force: true) } }
        } message: { row in
            Text("This removes the worktree and branch and loses \(row.loss) that are not on \(row.repo)'s main.")
        }
    }

    @ViewBuilder private func group(_ title: String, _ rows: [LooseEnds.Row], _ id: String, _ act: @escaping (LooseEnds.Row) -> Void) -> some View {
        if !rows.isEmpty {
            Text(title).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(id == "unmerged" ? skin.ink.danger : skin.ink.good)
            ForEach(rows, id: \.self) { r in
                let detail = [r.repo, r.ahead > 0 ? "\(r.ahead) ahead" : nil, r.dirty ? "uncommitted changes" : nil].compactMap { $0 }.joined(separator: " · ")
                line(icon: r.worktree == nil ? "arrow.triangle.branch" : "folder", name: r.branch, detail: detail, age: r.age,
                     does: r.worktree == nil ? "removes the branch" : "removes the worktree and the branch") { act(r) }
            }
        }
    }

    private func line(icon: String, name: String, detail: String, age: String, does: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18).opacity(skin.dim(0.6))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(name).font(skin.font(.code, 12, .heavy)).lineLimit(1)
                    Text(detail).font(skin.font(.label, 10)).opacity(skin.dim(0.6)).lineLimit(1)
                    Text(age).font(skin.font(.label, 10)).opacity(skin.dim(0.4))
                }
                Text("\(skin.wording.cleanUp): \(does)").font(skin.font(.label, 9)).opacity(skin.dim(0.45)).lineLimit(1)
            }
            Spacer(minLength: 8)
            NavButton(label: skin.wording.cleanUp, action: action)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.03)))
    }

    private struct Clean: Encodable, Sendable { let repoPath: String; let branch: String; let force: Bool
        enum CodingKeys: String, CodingKey { case repoPath = "repo_path", branch, force } }

    private func clean(_ r: LooseEnds.Row, force: Bool) async {
        _ = await store.call("project.clean", Clean(repoPath: r.repoPath, branch: r.branch, force: force), as: BoardStore.AnyJSON.self)
        await load()
    }
}
