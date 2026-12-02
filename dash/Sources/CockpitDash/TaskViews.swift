import AppKit
import DashCore
import SwiftUI

/// The task view for any board ref. Cockpit tickets get the full ticket panel; external items a lighter card,
/// which becomes the linked ticket's panel once mirrored.
struct TaskScreen: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let ref: String

    var body: some View {
        let entry = store.entries[ref]
        let color = store.color(account: entry?.account ?? "Internal")
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    NavButton(label: "← \(entry?.account.uppercased() ?? "HOME")") { nav.go(entry.map { .client($0.account) } ?? .home) }
                    if let e = entry {
                        Text("\(e.account) · \(e.project)").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundColor(color)
                    }
                    Spacer()
                    if let e = entry, !e.item.isDone { StartFocusButton(ref: ref) }
                }
                if ref.hasPrefix("cockpit:") {
                    TicketPanel(key: String(ref.dropFirst("cockpit:".count)), color: color)
                } else if let e = entry {
                    ItemPanel(item: e.item, color: color)
                } else {
                    Text("Not on the board anymore.").opacity(0.5)
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Cockpit ticket

struct TicketPanel: View {
    @Environment(BoardStore.self) private var store
    let key: String
    let color: Color
    @State private var t: TicketDetail?
    @State private var titleDraft = ""
    @State private var bodyDraft = ""
    @State private var editingBody = false
    @State private var comment = ""
    @State private var summary = ""
    @FocusState private var titleFocused: Bool

    var body: some View {
        Group {
            if let t { content(t) } else { ProgressView().controlSize(.small).padding(40) }
        }
        // Reload when the board changes; own edits reload explicitly.
        .task(id: "\(key)|\(store.board?.rev ?? "")") { await load() }
    }

    private func load() async {
        guard let d = await store.ticket(key) else { return }
        if !titleFocused { titleDraft = d.title }
        if !editingBody { bodyDraft = d.body }
        t = d
    }

    private func update(_ u: BoardStore.Update) async {
        await store.update(u)
        await load()
    }

    @ViewBuilder private func content(_ t: TicketDetail) -> some View {
        let closed = t.isClosed

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(t.key).font(.system(size: 13, weight: .heavy, design: .monospaced)).foregroundColor(color)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(color.opacity(0.15)))
                TextField("Title", text: $titleDraft)
                    .focused($titleFocused)
                    .onSubmit { Task { await update(.init(key: key, title: titleDraft)); Sound.click() } }
                    .textFieldStyle(.plain).font(.system(size: 26, weight: .black)).strikethrough(closed)
            }
            HStack(spacing: 6) {
                ForEach(TicketDetail.statuses, id: \.self) { s in
                    Chip(label: s.uppercased(), on: t.status == s, color: s == "done" ? .green : s == "canceled" ? .gray : color) {
                        Task { await update(.init(key: key, status: s)) }
                    }
                }
                Divider().frame(height: 18).padding(.horizontal, 6)
                ForEach(0..<4, id: \.self) { p in
                    Chip(label: "P\(p)", on: t.priority == p, color: [Neon.red, .orange, .cyan, .gray][p]) { Task { await update(.init(key: key, priority: p)) } }
                }
                Spacer()
                if let b = t.blockedBy { Text("⛔ blocked by \(b)").font(.system(size: 11, design: .monospaced)).foregroundColor(Neon.red) }
                Text(t.repo).font(.system(size: 11, design: .monospaced)).opacity(0.5)
            }
        }

        ClaudePanel(key: key)

        Panel("DESCRIPTION") {
            TextEditor(text: $bodyDraft)
                .font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 110)
                .onChange(of: bodyDraft) { _, v in editingBody = v != t.body }
            if editingBody {
                HStack {
                    Spacer()
                    NavButton(label: "REVERT") { bodyDraft = t.body; editingBody = false }
                    NavButton(label: "SAVE") { Task { editingBody = false; await update(.init(key: key, body: bodyDraft)) } }
                }
            }
        }
        if !t.links.isEmpty {
            Panel("CONTEXT") {
                ForEach(t.links, id: \.self) { l in
                    let url = l.path.flatMap { $0.isEmpty ? nil : URL(string: $0) }
                    HStack(spacing: 8) {
                        Image(systemName: l.kind == "waypoint" ? "lifepreserver" : l.kind == "meeting" ? "person.2.wave.2" : "link").foregroundColor(color)
                        Text(l.title ?? l.ref ?? "link").font(.system(size: 12, weight: .medium))
                        if let w = l.why, !w.isEmpty { Text(w).font(.system(size: 11)).opacity(0.5).lineLimit(1) }
                        Spacer()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.06)))
                    .contentShape(Rectangle())
                    .onTapGesture { if let url { NSWorkspace.shared.open(url) } }
                }
            }
        }
        Panel("ACTIVITY") {
            HStack {
                TextField("Add a comment…", text: $comment).onSubmit(postComment).textFieldStyle(.plain)
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.05)))
                NavButton(label: "POST", enabled: !comment.isEmpty, action: postComment)
            }
            ForEach(t.events.reversed()) { EventRow(event: $0, color: color) }
        }

        Panel(closed ? t.status.uppercased() : "FINISH") {
            if closed {
                HStack {
                    Image(systemName: "checkmark.seal.fill").foregroundColor(.green).shadow(color: .green, radius: 8)
                    Text("Closed.").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    NavButton(label: "↺ REOPEN") { Task { await store.undo("cockpit:\(key)"); await load() } }
                }
            } else {
                HStack(spacing: 14) {
                    TextField("Summary (optional): what got done?", text: $summary).textFieldStyle(.plain)
                        .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.05)))
                    CompleteSlider(color: color) {
                        let ok = await store.close(ticket: key, summary: summary)
                        await load()
                        return ok
                    }
                }
            }
        }
    }

    private func postComment() {
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        comment = ""
        Task {
            if let d = await store.comment(key, text) { t = d; Sound.click() }
        }
    }
}

/// One activity-feed entry.
struct EventRow: View {
    let event: TicketEvent
    let color: Color
    var body: some View {
        let (icon, c): (String, Color) = switch event.kind {
        case "comment": ("text.bubble.fill", color)
        case "closed": ("checkmark.seal.fill", .green)
        case "reopened", "closed-undone": ("arrow.uturn.backward", Neon.amber)
        case "claimed", "dispatched", "restarted": ("bolt.fill", .cyan)
        case "status": ("arrow.triangle.swap", .purple)
        default: ("circle.fill", .gray)
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(c).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(event.kind.uppercased()).font(.system(size: 9, weight: .heavy, design: .monospaced)).foregroundColor(c)
                    Text(Formatting.timestamp(event.at)?.formatted(date: .abbreviated, time: .shortened) ?? event.at)
                        .font(.system(size: 9, design: .monospaced)).opacity(0.4)
                }
                if !event.text.isEmpty { Text(event.text).font(.system(size: 12)).textSelection(.enabled) }
            }
            Spacer()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.025)))
    }
}

// MARK: - External item

struct ItemPanel: View {
    @Environment(BoardStore.self) private var store
    let item: Item
    let color: Color
    @State private var project = ""
    @State private var busy = false
    /// Right after mirroring, until the board shows the link.
    @State private var mirrored: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(item.source.uppercased()).font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundColor(color)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(color.opacity(0.15)))
                Text(item.title).font(.system(size: 26, weight: .black)).strikethrough(item.isDone)
            }
            HStack(spacing: 14) {
                let waiting = item.status == .waiting
                Tile(icon: "flag.fill", title: "STATUS", value: item.status.raw.uppercased(), sub: waiting ? "waiting on them" : "", color: waiting ? Neon.amber : color)
                Tile(icon: "calendar", title: "DUE", value: item.due ?? "-", sub: item.overdue ? "overdue" : "", color: item.overdue ? Neon.red : .cyan)
                if let u = item.url.flatMap(URL.init(string:)) {
                    Tile(icon: "arrow.up.right.square", title: "SOURCE", value: "OPEN", sub: "in \(item.source)", color: .purple) { NSWorkspace.shared.open(u) }
                }
            }
            if let k = item.ticket ?? mirrored {
                HStack {
                    Text("WORKED ON AS \(k)").font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundColor(.orange)
                    Text("closing the ticket finishes this item").font(.system(size: 10, design: .monospaced)).opacity(0.5)
                    Spacer()
                }
                TicketPanel(key: k, color: color)
            } else if !item.isDone {
                Panel("WORK ON THIS") {
                    Text("Mirror it as a local ticket. Pick the project (repo) to work in:").font(.system(size: 11)).opacity(0.6)
                    ProjectPicker(project: $project)
                    HStack {
                        Spacer()
                        NavButton(label: busy ? "…" : "MIRROR", enabled: !project.isEmpty && !busy) { mirror() }
                    }
                }
            }
            if item.ticket == nil && mirrored == nil {
                Panel(item.isDone ? "DONE" : "FINISH") {
                    HStack {
                        if item.isDone {
                            Image(systemName: "checkmark.seal.fill").foregroundColor(.green).shadow(color: .green, radius: 8)
                            Text("Closed.").font(.system(size: 13, weight: .semibold))
                            Spacer()
                            NavButton(label: "↺ REOPEN") { Task { await store.undo(item.ref) } }
                        } else {
                            Text("Slide when it's done.").font(.system(size: 12, design: .monospaced)).opacity(0.5)
                            Spacer()
                            CompleteSlider(color: color) { await store.complete(item.ref) }
                        }
                    }
                }
            }
        }
    }

    private func mirror() {
        busy = true
        Task {
            mirrored = await store.mirror(item.ref, project: project)
            busy = false
        }
    }
}
