import ADHDevCore
import SwiftUI

private typealias B = Tuning.Battle

enum ReaderTab: String, CaseIterable { case thread, ticket, all }
enum FightFocus: Hashable { case input, search }
enum ReadingPick: Equatable { case turn(Int), live }

/// "↳ answering 2 · <question>": the question the next message answers.
struct AnswerPin: Equatable { let key: String; let number: Int; let question: String }

/// What the fight screen's parts share: reading mode, the answer pin, search and the article being read.
@MainActor @Observable
final class FightUI {
    var reading = false
    var answering: AnswerPin?
    var searching = false
    var query = ""
    var pick: ReadingPick?
}

/// Scrolls the chat to a message (`ReaderItem.id`); `seq` makes a repeat of the same message count.
struct ThreadJump: Equatable { let id: String; let seq: Int }

/// The target's ticket as the Reader and the side column show it, parsed once when it loads.
struct TicketInfo: Equatable {
    let detail: TicketDetail
    let lines: [QuestBody.Line]
    let blocks: [MD.Block]

    init(_ d: TicketDetail) {
        detail = d
        lines = QuestBody.parse(d.body)
        blocks = MD.blocks(d.body)
    }
    var objectives: (done: Int, total: Int) {
        let goals = lines.compactMap { l -> Bool? in if case .objective(_, let d) = l { d } else { nil } }
        return (goals.filter { $0 }.count, goals.count)
    }
}

/// The right column: Thread, Ticket and All for the target. In reading mode it also holds the history list.
struct Reader: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String?
    let keys: [String]
    let ui: FightUI
    @Binding var tab: ReaderTab
    let ticket: TicketInfo?
    var focus: FocusState<FightFocus?>.Binding
    let answer: (Int, String) -> Void
    let quote: (String) -> Void
    let escape: () -> Void
    @State private var atBottom = true
    @State private var latest = 0
    @AppStorage(Prefs.Key.readerClean) private var clean = true

    var body: some View {
        VStack(spacing: 0) {
            header
            if ui.searching && tab == .thread { searchBar }
            Divider().opacity(0.3)
            content
        }
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.shade.opacity(0.78))
            .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.ink.opacity(0.15))))
        .clipShape(RoundedRectangle(cornerRadius: skin.r(10)))
    }

    private var header: some View {
        HStack(spacing: 4) {
            tabButton(.thread, skin.wording.readerThread + (key.map { " · " + ($0.split(separator: "-").last.map(String.init) ?? $0) } ?? ""))
            tabButton(.ticket, skin.wording.readerTicket)
            tabButton(.all, skin.wording.readerAll)
            if ui.reading { Text("reading mode · ⎵ or esc to return").font(skin.font(.label, 9, .heavy)).textCase(skin.caps).opacity(skin.dim(0.45)).padding(.leading, 10).lineLimit(1) }
            Spacer(minLength: 4)
            if tab == .thread, !atBottom, !ui.reading {
                Button { latest += 1 } label: {
                    Text("↓ latest").font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(skin.ink.primary.opacity(0.12)).overlay(Capsule().stroke(skin.ink.primary.opacity(0.5))))
                }.buttonStyle(.plain)
            }
            PillToggle(options: [(true, "Clean"), (false, "Verbose")], selection: $clean).help("Clean hides tool calls and warnings ⌃⇥")
            icon("magnifyingglass", help: "Search the thread ⌘F") { ui.searching.toggle(); if ui.searching { tab = .thread; focus.wrappedValue = .search } else { focus.wrappedValue = .input } }
            icon(ui.reading ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", help: "Reading mode ⎵") { ui.reading.toggle() }
        }
        .padding(.horizontal, 10).frame(height: 36)
    }

    private func tabButton(_ t: ReaderTab, _ label: String) -> some View {
        Button { tab = t } label: {
            Text(label).font(skin.font(.label, 11, .heavy)).textCase(skin.caps).lineLimit(1)
                .foregroundColor(tab == t ? skin.ink.primary : skin.ink.ink.opacity(0.55))
                .padding(.horizontal, 8).padding(.vertical, 7)
                .overlay(alignment: .bottom) { if tab == t { Rectangle().fill(skin.ink.primary).frame(height: 2) } }
        }.buttonStyle(.plain)
    }

    private func icon(_ name: String, help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 11, weight: .bold)).opacity(0.6).frame(width: 22, height: 22).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").opacity(0.5)
            TextField("search the thread", text: Binding(get: { ui.query }, set: { ui.query = $0 }))
                .textFieldStyle(.plain).font(skin.font(.body, 12)).focused(focus, equals: .search)
                .onKeyPress(.escape) { escape(); return .handled }
            if !ui.query.isEmpty {
                Button { ui.query = "" } label: { Image(systemName: "xmark.circle.fill").opacity(0.5) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(skin.ink.ink.opacity(0.05))
    }

    @ViewBuilder private var content: some View {
        if let key {
            switch tab {
            case .thread:
                let thread = fights.thread(key)
                if ui.reading {
                    ReadingMode(thread: thread, key: key, ui: ui, answer: answer, quote: quote)
                } else {
                    ThreadList(thread: thread, key: key, ui: ui, clean: clean, atBottom: $atBottom, latest: latest, answer: answer, quote: quote).id(key)
                }
            case .ticket: TicketTab(ticket: ticket)
            case .all: AllTab(keys: keys, target: key)
            }
        } else {
            Spacer()
        }
    }
}

/// The messages of one thread, oldest first, opening at the bottom. A marker at the end tells whether the end is
/// in view, which is what "↓ latest" in the header row follows.
struct ThreadList: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let thread: ThreadModel
    let key: String
    let ui: FightUI
    /// Passed in rather than read here: a second `@AppStorage` would break the toggle's animation.
    let clean: Bool
    @Binding var atBottom: Bool
    let latest: Int
    /// A click on the chat's route strip: scrolls to the message and lights it for a moment.
    var jump: ThreadJump? = nil
    var openRoute: (Int) -> Void = { _ in }
    var branch: ((Int) -> Void)? = nil
    let answer: (Int, String) -> Void
    let quote: (String) -> Void
    @State private var viewport = CGFloat.zero
    @State private var flash: String?
    /// The end marker is in view.
    @State private var near = true
    /// The reader has scrolled by hand (macOS 15+); until then the list follows new content.
    @State private var userScrolled = false
    /// When the content last grew: growth pushes the end marker away, which must not count as the reader leaving.
    @State private var grew = Date.distantPast

    private func sync() { atBottom = near || !userScrolled }

    /// Scrolls to the end now and again as lazily built rows settle their real heights.
    private func follow(_ sv: ScrollViewProxy) {
        grew = Date()
        guard atBottom else { return }
        sv.scrollTo("end", anchor: .bottom)
        Task {
            for ms in [150, 400] {
                try? await Task.sleep(for: .milliseconds(ms))
                if atBottom { sv.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    /// The pinned question's number when it is one of `item`'s.
    private func pinned(in item: ReaderItem) -> Int? {
        guard let p = ui.answering, p.key == key, item.questions.indices.contains(p.number - 1), item.questions[p.number - 1] == p.question else { return nil }
        return p.number
    }

    var body: some View {
        let all = clean ? thread.cleanItems : thread.items
        let items = ui.searching && !ui.query.isEmpty ? all.filter { ThreadSearch.matches($0.message, ui.query) } : all
        ScrollViewReader { sv in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if thread.more {
                        Button {
                            let first = items.first?.id
                            Task { await fights.loadOlder(key); if let first { sv.scrollTo(first, anchor: .top) } }
                        } label: { Text(thread.loading ? "loading…" : "load older").font(skin.font(.label, 10, .semibold)).foregroundColor(skin.ink.primary) }
                            .buttonStyle(.plain).frame(maxWidth: .infinity)
                    }
                    if items.isEmpty {
                        Text(!thread.loaded ? "…" : ui.query.isEmpty ? "No conversation yet. Say something to Claude." : "Nothing matches “\(ui.query)”.")
                            .font(skin.font(.body, 12)).opacity(skin.dim(0.5)).frame(maxWidth: .infinity).padding(.top, 20)
                    }
                    ForEach(items) { item in
                        MessageView(item: item, key: key, pinned: pinned(in: item), highlighted: flash == item.id, answer: answer, quote: quote, branch: branch).id(item.id)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .leading)), removal: .opacity.combined(with: .scale(scale: 0.96))))
                            .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .leading)), removal: .opacity.combined(with: .scale(scale: 0.96))))
                        if item.message.role == .claude, !item.message.live, let c = item.message.turn.flatMap({ thread.cards[$0] }) {
                            ChangeCardView(card: c) { openRoute(c.turn) }
                        }
                        if item.message.role == .claude, !item.message.live, let t = item.message.turn {
                            ForEach(thread.notes.filter { $0.by == "claude" && $0.turn == t }) { n in
                                PinItRow(note: n) { Task { await fights.note(key, "note.pin", NoteArgs(id: n.id, pinned: true)) } }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("thread")).minY } action: { y in
                            if Date().timeIntervalSince(grew) > 0.4 { near = y <= viewport + 24; sync() }
                        }
                        .onDisappear { if Date().timeIntervalSince(grew) > 0.4 { near = false; sync() } }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.82), value: clean)
                .padding(14)
            }
            .coordinateSpace(name: "thread")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
            .task(id: thread.loaded) { follow(sv) }
            .defaultScrollAnchor(.bottom)
            .onChange(of: latest) { _, _ in withAnimation { sv.scrollTo("end", anchor: .bottom) } }
            .onChange(of: thread.items.last?.id) { _, _ in follow(sv) }
            .onChange(of: thread.items.last?.words) { _, _ in follow(sv) }
            .onChange(of: jump) { _, j in
                guard let j else { return }
                withAnimation { sv.scrollTo(j.id, anchor: .center); flash = j.id }
                Task { try? await Task.sleep(for: .seconds(1.2)); withAnimation { if flash == j.id { flash = nil } } }
            }
            .onChange(of: userScrolled) { _, _ in sync() }
            .modifier(ScrollIntent(userScrolled: $userScrolled))
        }
    }
}

/// The full ticket: objectives, description, links and the comments (collapsed).
private struct TicketTab: View {
    @Environment(\.skin) private var skin
    let ticket: TicketInfo?

    var body: some View {
        ScrollView {
            if let t = ticket {
                let d = t.detail
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(d.key).font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.boss)
                        Text("P\(d.priority)").font(skin.font(.label, 9, .heavy)).foregroundColor(skin.priority(d.priority))
                        Text(d.status).font(skin.font(.label, 9, .heavy)).textCase(skin.caps).opacity(skin.dim(0.5))
                        Spacer()
                        if let p = d.project { Text("◆ \(p)").font(skin.font(.label, 9)).opacity(skin.dim(0.5)).lineLimit(1) }
                    }
                    Text(d.title).font(skin.font(.title, 18, .black)).fixedSize(horizontal: false, vertical: true)
                    if t.blocks.isEmpty { Text("No description.").font(skin.font(.body, 12)).opacity(skin.dim(0.45)) }
                    MarkdownView(blocks: t.blocks.map(RBlock.init), size: 13)
                    if !d.links.isEmpty {
                        Text("Context").font(skin.font(.label, 9, .heavy)).textCase(skin.caps).opacity(skin.dim(0.5)).padding(.top, 4)
                        ForEach(d.links, id: \.self) { l in
                            Text("▸ " + (l.title ?? l.ref ?? "link")).font(skin.font(.body, 12)).foregroundColor(skin.ink.primary).lineLimit(1)
                        }
                    }
                    let comments = d.events.filter { $0.kind == "comment" }
                    if !comments.isEmpty {
                        DisclosureGroup("Comments · \(comments.count)") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(comments) { c in Text(c.text).font(skin.font(.body, 12)).opacity(skin.dim(0.8)).frame(maxWidth: .infinity, alignment: .leading) }
                            }.padding(.top, 6)
                        }
                        .font(skin.font(.label, 10, .heavy))
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            } else {
                Text("…").opacity(skin.dim(0.4)).padding(14)
            }
        }
    }
}

/// Today's combat log: every boss merged by time, filterable to the target.
private struct AllTab: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let keys: [String]
    let target: String
    @AppStorage(Prefs.Key.logSize) private var size = B.logSizeDefault
    @AppStorage(Prefs.Key.logTargetOnly) private var targetOnly = false

    var body: some View {
        let logs = keys.map { (key: $0, log: fights.session($0)?.view?.log ?? []) }
        let rows = CombatLog.merge(logs, filter: targetOnly ? .target(target) : .all)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Chip(label: skin.wording.logAll, on: !targetOnly, color: skin.ink.primary) { targetOnly = false }
                Chip(label: target, on: targetOnly, color: skin.ink.primary) { targetOnly = true }
                Spacer()
                Chip(label: "A−", on: false, color: skin.ink.muted) { size = max(B.logSizeMin, size - 1) }
                Chip(label: "A+", on: false, color: skin.ink.muted) { size = min(B.logSizeMax, size + 1) }
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in row(r, multi: keys.count > 1).id(i) }
                    }
                    .font(skin.font(.label, size))
                }
                .onAppear { sv.scrollTo(rows.count - 1, anchor: .bottom) }
                .onChange(of: rows.count) { _, n in withAnimation { sv.scrollTo(n - 1, anchor: .bottom) } }
            }
        }
        .padding(12)
    }

    private func row(_ r: CombatLog.Row, multi: Bool) -> some View {
        let (icon, tone) = CombatLog.look(r.entry.role)
        let color = skin.log(tone)
        let quiet = r.entry.role == "status" || r.entry.role == "turn"
        let text = r.entry.role == "phase" ? CombatLog.phaseLine(r.entry, words: skin.wording) : r.entry.role == "turn" ? "turn over" + ((r.entry.text ?? "").isEmpty ? "" : " · \(r.entry.text ?? "")") : (r.entry.text ?? "")
        return HStack(alignment: .top, spacing: 6) {
            Text(r.time?.formatted(.dateTime.hour().minute().second()) ?? "").opacity(skin.dim(0.35))
            Text(icon).foregroundColor(color).frame(width: 12)
            if multi { Text(r.key).opacity(skin.dim(0.5)) }
            Text(text).foregroundColor(color.opacity(quiet ? 0.7 : 1)).lineLimit(r.entry.role == "say" || r.entry.role == "user" ? 3 : 1)
        }
    }
}

/// Notes that the reader scrolled by hand, so a list that follows new content stops doing so. Before macOS 15 there
/// is no such signal and the list keeps following.
private struct ScrollIntent: ViewModifier {
    @Binding var userScrolled: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollPhaseChange { _, new in if new == .interacting || new == .decelerating { userScrolled = true } }
        } else {
            content
        }
    }
}
