import AppKit
import ADHDevCore
import SwiftUI

/// The task view for any board ref. ADHDev tickets get the full ticket panel; external items a lighter card,
/// which becomes the linked ticket's panel once mirrored.
struct TaskScreen: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let ref: String

    var body: some View {
        let entry = store.entries[ref]
        let color = skin.account(store.hex(account: entry?.account ?? "Internal"))
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    NavButton(label: "← \(entry.map { store.title(account: $0.account) } ?? "Home")") { nav.go(entry.map { .client($0.account) } ?? .home) }
                    if let e = entry {
                        Text("\(store.title(account: e.account)) · \(e.project)").font(skin.font(.label, 11, .semibold)).foregroundColor(color)
                    }
                    Spacer()
                    if let e = entry, !e.item.isDone { StartFocusButton(ref: ref) }
                }
                if let key = ref.ticketKey {
                    TicketPanel(key: key, color: color)
                } else if let e = entry {
                    ItemPanel(item: e.item, color: color)
                } else {
                    Text("Not on the board anymore.").opacity(skin.dim(0.5))
                }
            }
            .padding(20)
        }
    }
}

// MARK: - ADHDev ticket

struct TicketPanel: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    let key: String
    let color: Color
    @State private var t: TicketDetail?
    @State private var titleDraft = ""
    @State private var bodyDraft = ""
    @State private var editingBody = false
    @State private var comment = ""
    @State private var summary = ""
    @State private var whereIs: Where?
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
        whereIs = d.phase == nil ? nil : await store.whereIs(key)
    }

    private func update(_ u: BoardStore.Update) async {
        await store.update(u)
        await load()
    }

    @ViewBuilder private func content(_ t: TicketDetail) -> some View {
        let closed = t.isClosed

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(t.key).font(skin.font(.code, 13, .heavy)).foregroundColor(color)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(color.opacity(0.15)))
                TextField("Title", text: $titleDraft)
                    .focused($titleFocused)
                    .onSubmit { Task { await update(.init(key: key, title: titleDraft)); Sound.click() } }
                    .textFieldStyle(.plain).font(skin.font(.title, 26, .black)).strikethrough(closed)
            }
            if let phase = t.phase {
                HStack(spacing: 10) {
                    PhaseStepper(phase: phase)
                    Spacer()
                    if let w = whereIs { whereChip(w) }
                }
            }
            HStack(spacing: 6) {
                ForEach(TicketDetail.statuses, id: \.self) { s in
                    Chip(label: s, on: t.status == s, color: s == "done" ? skin.ink.good : s == "canceled" ? skin.ink.muted : color) {
                        Task { await update(.init(key: key, status: s)) }
                    }
                }
                Divider().frame(height: 18).padding(.horizontal, 6)
                ForEach(0..<4, id: \.self) { p in
                    Chip(label: "P\(p)", on: t.priority == p, color: skin.priority(p)) { Task { await update(.init(key: key, priority: p)) } }
                }
                Spacer()
                if let b = t.blockedBy { Text("⛔ blocked by \(b)").font(skin.font(.label, 11)).foregroundColor(skin.ink.danger) }
                NavButton(label: "Workbench") { nav.go(.workbench(key)) }
                Text(t.repo).font(skin.font(.label, 11)).opacity(skin.dim(0.5))
            }
        }

        ClaudePanel(key: key, detail: t)

        Panel("Description") {
            TextEditor(text: $bodyDraft)
                .font(skin.font(.body, 13)).scrollContentBackground(.hidden).frame(minHeight: 110)
                .onChange(of: bodyDraft) { _, v in editingBody = v != t.body }
            if editingBody {
                HStack {
                    Spacer()
                    NavButton(label: "Revert") { bodyDraft = t.body; editingBody = false }
                    NavButton(label: "Save") { Task { editingBody = false; await update(.init(key: key, body: bodyDraft)) } }
                }
            }
        }
        if !t.links.isEmpty {
            Panel("Context") {
                ForEach(t.links, id: \.self) { l in
                    let url = l.path.flatMap { $0.isEmpty ? nil : URL(string: $0) }
                    HStack(spacing: 8) {
                        Image(systemName: l.kind == "waypoint" ? "lifepreserver" : l.kind == "meeting" ? "person.2.wave.2" : "link").foregroundColor(color)
                        Text(l.title ?? l.ref ?? "link").font(skin.font(.body, 12, .medium))
                        if let w = l.why, !w.isEmpty { Text(w).font(skin.font(.body, 11)).opacity(skin.dim(0.5)).lineLimit(1) }
                        Spacer()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(color.opacity(0.06)))
                    .contentShape(Rectangle())
                    .onTapGesture { if let url { NSWorkspace.shared.open(url) } }
                }
            }
        }
        Panel("Activity") {
            HStack {
                TextField("Add a comment…", text: $comment).onSubmit(postComment).textFieldStyle(.plain)
                    .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.05)))
                NavButton(label: "Post", enabled: !comment.isEmpty, action: postComment)
            }
            ForEach(t.events.reversed()) { EventRow(event: $0, color: color) }
        }

        Panel(closed ? t.status : "Finish") {
            if closed {
                HStack {
                    Image(systemName: "checkmark.seal.fill").foregroundColor(skin.ink.good).glow(skin.ink.good, 8)
                    Text("Closed.").font(skin.font(.body, 13, .semibold))
                    Spacer()
                    NavButton(label: "↺ Reopen") { Task { await store.undo("adhd:\(key)"); await load() } }
                }
            } else {
                HStack(spacing: 14) {
                    TextField("Summary (optional): what got done?", text: $summary).textFieldStyle(.plain)
                        .padding(10).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.05)))
                    HoldRelease(color: color) {
                        let ok = await store.close(ticket: key, summary: summary)
                        await load()
                        return ok
                    }
                }
            }
        }
    }

    private func whereChip(_ w: Where) -> some View {
        let state = WhereState.of(w)
        let c = state.tone.color(skin.ink)
        return Text(skin.wording.whereLabel(w.branch, state)).font(skin.font(.code, 11, .heavy)).foregroundColor(c).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(c.opacity(0.1)).overlay(Capsule().stroke(c.opacity(0.5))))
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
    @Environment(\.skin) private var skin
    let event: TicketEvent
    let color: Color
    var body: some View {
        let (icon, c): (String, Color) = switch event.kind {
        case "comment": ("text.bubble.fill", color)
        case "closed": ("checkmark.seal.fill", skin.ink.good)
        case "reopened", "closed-undone": ("arrow.uturn.backward", skin.ink.warn)
        case "claimed", "dispatched", "restarted": ("bolt.fill", skin.ink.primary)
        case "status": ("arrow.triangle.swap", skin.ink.xp)
        default: ("circle.fill", skin.ink.muted)
        }
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(c).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(event.kind).font(skin.font(.label, 9, .heavy)).textCase(skin.caps).foregroundColor(c)
                    Text(Formatting.timestamp(event.at)?.formatted(date: .abbreviated, time: .shortened) ?? event.at)
                        .font(skin.font(.label, 9)).opacity(skin.dim(0.4))
                }
                if !event.text.isEmpty { Text(event.text).font(skin.font(.body, 12)).textSelection(.enabled) }
            }
            Spacer()
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.025)))
    }
}

// MARK: - External item

struct ItemPanel: View {
    @Environment(\.skin) private var skin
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
                Text(item.source).font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(color)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(color.opacity(0.15)))
                Text(item.title).font(skin.font(.title, 26, .black)).strikethrough(item.isDone)
            }
            HStack(spacing: 14) {
                let waiting = item.status == .waiting
                Tile(icon: "flag.fill", title: "Status", value: skin.cased(item.status.raw), sub: waiting ? "blocker" : "", color: waiting ? skin.ink.warn : color)
                Tile(icon: "calendar", title: "Due", value: item.due ?? "-", sub: item.overdue ? "overdue" : "", color: item.overdue ? skin.ink.danger : skin.ink.primary)
                if let u = item.url.flatMap(URL.init(string:)) {
                    Tile(icon: "arrow.up.right.square", title: "Source", value: skin.cased("Open"), sub: "in \(item.source)", color: skin.ink.xp) { NSWorkspace.shared.open(u) }
                }
            }
            if let k = item.ticket ?? mirrored {
                HStack {
                    Text(skin.cased("Worked on as") + " \(k)").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.heat)
                    Text("closing the ticket finishes this item").font(skin.font(.label, 10)).opacity(skin.dim(0.5))
                    Spacer()
                }
                TicketPanel(key: k, color: color)
            } else if !item.isDone {
                Panel("Work on this") {
                    Text("Mirror it as a local ticket. Pick the project (repo) to work in:").font(skin.font(.body, 11)).opacity(skin.dim(0.6))
                    ProjectPicker(project: $project)
                    HStack {
                        Spacer()
                        NavButton(label: busy ? "…" : "Mirror", enabled: !project.isEmpty && !busy) { mirror() }
                    }
                }
            }
            if item.ticket == nil && mirrored == nil {
                Panel(item.isDone ? "Done" : "Finish") {
                    HStack {
                        if item.isDone {
                            Image(systemName: "checkmark.seal.fill").foregroundColor(skin.ink.good).glow(skin.ink.good, 8)
                            Text("Closed.").font(skin.font(.body, 13, .semibold))
                            Spacer()
                            NavButton(label: "↺ Reopen") { Task { await store.undo(item.ref) } }
                        } else {
                            Text("Hold, then release when it's done.").font(skin.font(.label, 12)).opacity(skin.dim(0.5))
                            Spacer()
                            HoldRelease(color: color) { await store.complete(item.ref) }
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
