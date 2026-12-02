import AppKit
import DashCore
import SwiftUI

/// The full ticket over the Prep screen: description (with its acceptance criteria), the last Claude session on it,
/// objectives to bring into the round, links and comments. Keys are handled by `PrepScreen`: ⏎ adds, ↑↓ step, Esc
/// closes.
struct QuickLook: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let entry: Entry
    let canAdd: Bool
    /// Zero-based index and count of the Pick list.
    let position: (Int, Int)
    @Binding var picked: [String]
    let canSplit: Bool
    let onAdd: () -> Void
    let onSplit: () -> Void
    let onClose: () -> Void

    @State private var detail: TicketDetail?
    @State private var summary: LastSession.Summary?
    @State private var loading = true
    @State private var showComments = false

    private var it: Item { entry.item }
    private var color: Color { skin.account(store.hex(account: entry.account)) }
    private var objectives: [TicketObjective] { detail.map { TicketObjectives.parse($0.body) } ?? [] }
    private var comments: [TicketEvent] { detail?.events.filter { $0.kind == "comment" } ?? [] }

    var body: some View {
        ZStack {
            skin.ink.shade.opacity(0.6).ignoresSafeArea().onTapGesture(perform: onClose)
            VStack(spacing: 0) {
                header
                Divider().overlay(skin.ink.ink.opacity(0.12))
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { article.padding(20).frame(maxWidth: .infinity, alignment: .leading) }
                    Divider().overlay(skin.ink.ink.opacity(0.12))
                    ScrollView { aside.padding(16) }.frame(width: 260)
                }
                Divider().overlay(skin.ink.ink.opacity(0.12))
                footer
            }
            .frame(maxWidth: 940, maxHeight: 640)
            .background(RoundedRectangle(cornerRadius: skin.r(16)).fill(skin.ink.bg).overlay(RoundedRectangle(cornerRadius: skin.r(16)).stroke(color.opacity(0.5), lineWidth: 1.5)))
            .clipShape(RoundedRectangle(cornerRadius: skin.r(16)))
            .glow(color.opacity(0.3), 24)
            .padding(40)
        }
        .task(id: it.ref) { await load() }
    }

    private func load() async {
        detail = nil; summary = nil; showComments = false
        guard let key = it.ticket else { loading = false; return }
        loading = true
        let d = await store.ticket(key)
        let turn = try? await store.api.thread(key, limit: 1).turns.first
        guard !Task.isCancelled else { return }
        detail = d
        summary = LastSession.summary(turn: turn, events: d?.events ?? [])
        loading = false
    }

    // MARK: pieces

    private var header: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: skin.r(2)).fill(color).frame(width: 4, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(it.title).font(skin.font(.title, 17, .bold)).lineLimit(1)
                HStack(spacing: 6) {
                    if let t = it.ticket { Text(t).font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.heat) }
                    Text("\(entry.account) · \(entry.project)").foregroundColor(color)
                    if let p = detail?.priority ?? it.priority { Text("P\(p)") }
                    Text(detail?.status ?? it.status.raw)
                    if let d = it.due { Text("due \(d)").foregroundColor(it.overdue ? skin.ink.danger : skin.ink.ink) }
                }
                .font(skin.font(.label, 10)).opacity(skin.dim(0.8))
            }
            Spacer()
            Text("\(position.0 + 1) of \(position.1) · ↑↓").font(skin.font(.label, 10)).opacity(skin.dim(0.5))
            Chip(label: "esc", on: false, color: skin.ink.muted, action: onClose)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    @ViewBuilder private var article: some View {
        VStack(alignment: .leading, spacing: 12) {
            if it.ticket == nil {
                external
            } else if loading {
                Text("Loading…").font(skin.font(.label, 11)).opacity(skin.dim(0.5))
            } else if let d = detail {
                if d.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No description.").font(skin.font(.body, 12)).opacity(skin.dim(0.5))
                } else {
                    QLMarkdown(text: d.body)
                }
            } else {
                Text("The ticket could not be loaded.").font(skin.font(.body, 12)).foregroundColor(skin.ink.warn)
            }
            if let s = summary, !s.isEmpty { lastSession(s) }
            if !comments.isEmpty { commentsSection }
        }
    }

    /// A Secretary item has no body: what the board knows, and what picking does.
    private var external: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(it.source).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.6))
            if let d = it.due { Text("Due \(d)").font(skin.font(.body, 12)) }
            if let u = it.url { Text(u).font(skin.font(.label, 10)).opacity(skin.dim(0.6)).textSelection(.enabled) }
            Text(skin.wording.mirrorNote.prefix(1).uppercased() + skin.wording.mirrorNote.dropFirst()).font(skin.font(.body, 12)).opacity(skin.dim(0.7))
        }
    }

    private func lastSession(_ s: LastSession.Summary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(skin.wording.lastSession).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.boss)
            if !s.reply.isEmpty { Text(s.reply).font(skin.font(.body, 12)) }
            if let c = s.closed { Text("Closed: \(c)").font(skin.font(.body, 12)).opacity(skin.dim(0.7)) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.boss.opacity(0.08)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.boss.opacity(0.3))))
    }

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showComments.toggle() } label: {
                Text("\(showComments ? "▾" : "▸") \(comments.count) comment\(comments.count == 1 ? "" : "s")").font(skin.font(.label, 11, .heavy)).opacity(skin.dim(0.7))
            }
            .buttonStyle(.plain)
            if showComments {
                ForEach(comments) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(c.at.prefix(10))).font(skin.font(.label, 9)).opacity(skin.dim(0.5))
                        Text(c.text).font(skin.font(.body, 12))
                    }
                }
            }
        }
    }

    private var aside: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(skin.wording.bringObjectives).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.6))
            if objectives.isEmpty {
                Text(loading && it.ticket != nil ? "…" : "No objectives in this ticket.").font(skin.font(.body, 11)).opacity(skin.dim(0.5))
            }
            ForEach(Array(objectives.enumerated()), id: \.offset) { _, o in objective(o) }
            if !picked.isEmpty { Text("\(picked.count) picked · they steer Claude's first turn").font(skin.font(.label, 9)).foregroundColor(skin.ink.good) }
            if let links = detail?.links.filter({ $0.title != nil || $0.ref != nil }), !links.isEmpty {
                Divider().overlay(skin.ink.ink.opacity(0.12))
                ForEach(Array(links.enumerated()), id: \.offset) { _, l in link(l) }
            }
            Divider().overlay(skin.ink.ink.opacity(0.12))
            if canSplit { NavButton(label: skin.wording.splitAsk, action: onSplit) }
            if let u = it.url.flatMap(URL.init(string:)) { NavButton(label: "Open in tracker") { NSWorkspace.shared.open(u) } }
        }
    }

    private func objective(_ o: TicketObjective) -> some View {
        let on = o.done || picked.contains(o.text)
        return Button {
            if let i = picked.firstIndex(of: o.text) { picked.remove(at: i) } else { picked.append(o.text) }
        } label: {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: on ? "checkmark.square.fill" : "square").foregroundColor(o.done ? skin.ink.muted : skin.ink.good)
                Text(o.text.replacingOccurrences(of: "`", with: "")).font(skin.font(.body, 11)).multilineTextAlignment(.leading).strikethrough(o.done).opacity(o.done ? 0.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(o.done)
    }

    @ViewBuilder private func link(_ l: TicketLink) -> some View {
        let text = l.title ?? l.ref ?? l.path ?? ""
        if let u = l.ref.flatMap(URL.init(string:)), u.scheme?.hasPrefix("http") == true {
            Link(text, destination: u).font(skin.font(.body, 11))
        } else {
            Text(text).font(skin.font(.body, 11)).opacity(skin.dim(0.8))
        }
    }

    private var footer: some View {
        HStack {
            Text("double-click or space opens · ↑↓ next · esc closes").font(skin.font(.label, 10)).opacity(skin.dim(0.5))
            Spacer()
            if !canAdd { Text("Pick a project first").font(skin.font(.label, 10)).foregroundColor(skin.ink.warn) }
            NavButton(label: "\(skin.wording.addToLineup) \(it.ticket ?? "") · ⏎", enabled: canAdd, action: onAdd)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }
}

/// A ticket body as blocks. Private to Quick Look until the Reader's markdown view lands; fold the two together then.
private struct QLMarkdown: View {
    @Environment(\.skin) private var skin
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MD.blocks(text).enumerated()), id: \.offset) { _, b in block(b) }
        }
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    @ViewBuilder private func block(_ b: MD.Block) -> some View {
        switch b {
        case .heading(let level, let t): Text(inline(t)).font(skin.font(.title, level <= 1 ? 18 : level == 2 ? 15 : 13, .bold)).padding(.top, 4)
        case .paragraph(let t): Text(inline(t)).font(skin.font(.body, 12))
        case .quote(let t): Text(inline(t)).font(skin.font(.body, 12)).opacity(skin.dim(0.7)).padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(skin.ink.ink.opacity(0.25)).frame(width: 2) }
        case .bullets(let items): list(items) { _ in "•" }
        case .numbered(let items): list(items) { "\($0 + 1)." }
        case .code(_, let lines, _):
            Text(lines.joined(separator: "\n")).font(skin.font(.code, 11)).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: skin.r(6)).fill(skin.ink.ink.opacity(0.07)))
        }
    }

    private func list(_ items: [String], marker: @escaping (Int) -> String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    let box = t.hasPrefix("[ ] ") ? "☐" : t.hasPrefix("[x] ") || t.hasPrefix("[X] ") ? "☑" : nil
                    Text(box ?? marker(i)).font(skin.font(.label, 11)).opacity(skin.dim(0.6))
                    Text(inline(box == nil ? t : String(t.dropFirst(4)))).font(skin.font(.body, 12))
                }
            }
        }
    }
}
