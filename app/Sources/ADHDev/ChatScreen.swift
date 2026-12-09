import ADHDevCore
import SwiftUI

/// The chat home: one session's conversation under a header (title, route, focus timer), the permission strip and a
/// composer. `fight` is set for a fight opened from elsewhere; at home it shows the session last opened, else the
/// latest fight, else the empty state, where the first message starts a task.
struct ChatScreen: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var board
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let fight: Int?
    @State private var text = ""
    @State private var ui = FightUI()
    /// "+ New": the empty state even when sessions exist.
    @State private var fresh = false
    @State private var jump: ThreadJump?
    @State private var atBottom = true
    @State private var latest = 0
    @State private var starting = false
    @State private var openNote: Int?
    @State private var canvas = false
    @State private var canvasFocus: String?
    /// The end-of-block review on the canvas: the digest, the cards to replay and how many have lit.
    @State private var review: (digest: ReviewDigest, ids: [String], lit: Int)?
    @State private var replaying: Task<Void, Never>?
    private static let zoom = Animation.easeInOut(duration: 0.3)
    /// The open post-it's title as typed; closing it commits or drops it.
    @State private var draft = ""
    @AppStorage(Prefs.Key.readerClean) private var clean = true
    @FocusState private var focused: Bool

    /// The session on screen; nil shows the empty state.
    private var key: String? {
        let keys: [String]
        if let fight { keys = fights.fight(id: fight)?.keys ?? [] }
        else if fresh { keys = [] }
        else { keys = (fights.target.flatMap { fights.fight(of: $0) } ?? fights.fights.last)?.keys ?? [] }
        return fights.target.flatMap { keys.contains($0) ? $0 : nil } ?? keys.first
    }

    var body: some View {
        let key = key
        VStack(spacing: 0) {
            if let key { chat(key) } else { empty }
        }
        .background(skin.ink.stage)
        .background { Button("") { Sound.click(); withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { clean.toggle() } }.keyboardShortcut(.tab, modifiers: .control).opacity(0).allowsHitTesting(false) }
        .task { focused = true }
        .onChange(of: key, initial: true) { _, k in
            if let k { fights.target = k }
        }
        .onChange(of: fights.loaded) { _, loaded in if loaded, let fight, fights.fight(id: fight) == nil { nav.go(.home) } }
    }

    // MARK: states

    private func chat(_ key: String) -> some View {
        let thread = fights.thread(key)
        return VStack(spacing: 0) {
            header(key, thread)
            NoteRail(notes: thread.notes, open: $openNote) { n in AnyView(postIt(n.id, key, thread)) }
            Divider().overlay(skin.ink.ink.opacity(0.1))
            if canvas {
                RouteCanvas(route: thread.route, notes: thread.notes, title: fights.boss(key)?.boss.title ?? key, act: { name, args in Task { await fights.note(key, name, args) } },
                            open: $openNote, post: { n in AnyView(postIt(n.id, key, thread)) }, focus: canvasFocus,
                            openChat: { toChat(key, thread, $0) }, branch: { branch(key, $0) }, openBranch: open,
                            lit: review.map { Set($0.ids.prefix($0.lit)) }, fitTo: review?.ids ?? []).id(key)
                    .overlay(alignment: .bottom) {
                        if let r = review, r.lit >= r.ids.count {
                            ReviewBanner(digest: r.digest, breakMin: board.breakOffer,
                                         takeBreak: { if let m = board.breakOffer { Task { await board.startBreak(m) } }; endReview(); toChat(key, thread, nil) },
                                         backToChat: { endReview(); toChat(key, thread, nil) })
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .transition(.scale(scale: 3).combined(with: .opacity))
            } else {
                ThreadList(thread: thread, key: key, ui: ui, clean: clean, atBottom: $atBottom, latest: latest, jump: jump,
                           openRoute: { toCanvas(thread, focus: RouteJump.leg(ofTurn: $0, in: thread.route)) },
                           branch: { branch(key, $0) },
                           answer: { n, q in ui.answering = AnswerPin(key: key, number: n, question: q); focused = true },
                           quote: { text = Quote.insert($0, into: text); focused = true }).id(key)
                    .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification < 0.75 { toCanvas(thread) } })
                PermissionStrip(key: key).padding(.top, 8)
                if let a = ui.answering, a.key == key { pin(a) }
                Composer(text: $text, focused: $focused, placeholder: "Reply to Claude. Return sends, Shift-Return adds a line.", key: key, working: working(key),
                         send: { s in send(s, to: key) }, stop: { Task { await fights.cancel(key) } })
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
        }
        .onChange(of: openNote) { old, n in
            if n != nil { focused = false }
            if let old, old != n, let s = thread.notes.first(where: { $0.id == old })?.title {
                switch NoteEdit.close(draft: draft, stored: s) {
                case .commit(let t): Task { await fights.note(key, "note.update", NoteArgs(id: old, title: t)) }
                case .dismiss: Task { await fights.note(key, "note.dismiss", NoteArgs(id: old)) }
                case .keep: break
                }
            }
            draft = thread.notes.first { $0.id == n }?.title ?? ""
        }
        .background { Button("") { if !canvas { toCanvas(thread) } }.keyboardShortcut(.upArrow, modifiers: .command).opacity(0).allowsHitTesting(false) }
        .onChange(of: board.focus?.last?.id) { _, _ in
            if let last = board.focus?.last, board.focus?.active == nil { blockEnded(key, last) }
        }
        .watchSessions([key])
        .task(id: key) { await fights.loadThread(key) }
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("What do you want to work on?").font(skin.font(.title, 22, .black))
            Composer(text: $text, focused: $focused, placeholder: "Describe it. Return starts, Shift-Return adds a line.", key: nil, working: starting,
                     send: start, stop: {})
                .frame(maxWidth: 640)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func header(_ key: String, _ thread: ThreadModel) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(fights.boss(key)?.boss.title ?? key).font(skin.font(.title, 15, .black)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(key).font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.boss)
                    if let p = thread.route.parent {
                        Button { open(p) } label: { Text("↰ Branch of \(p)").font(skin.font(.code, 10, .heavy)).foregroundColor(skin.ink.primary) }
                            .buttonStyle(.plain).help("Open the chat this one branched from")
                    }
                }
            }
            RouteStripView(items: RouteStrip.items(thread.turns, route: thread.route)) { guard !$0.inherited else { return }; jump = ThreadJump(id: $0.messageID, seq: (jump?.seq ?? 0) + 1) }
            Spacer(minLength: 8)
            if !atBottom {
                Button { latest += 1 } label: { Text("↓ latest").font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary) }.buttonStyle(.plain)
            }
            Button { Task { await addNote(key) } } label: { Text("+ Note").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.primary) }.buttonStyle(.plain)
            Button { fresh = true; focused = true } label: { Text("+ New").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.primary) }.buttonStyle(.plain)
            PillToggle(options: [(true, "Clean"), (false, "Verbose")], selection: $clean).help("Clean hides tool calls and warnings ⌃⇥")
            Button { if canvas { toChat(key, thread, nil) } else { toCanvas(thread) } } label: {
                Text(canvas ? "Chat" : "Route").font(skin.font(.label, 12, .heavy)).textCase(skin.caps)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().stroke(skin.ink.ink.opacity(0.2)))
            }.buttonStyle(.plain).help(canvas ? "Back to the chat" : "Look back over the route")
            FocusDock()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// Chat to canvas: the canvas opens with `focus` (default the newest leg) selected and centred.
    private func toCanvas(_ thread: ThreadModel, focus: String? = nil) {
        canvasFocus = focus ?? RouteJump.current(thread.route)
        withAnimation(reduceMotion ? nil : Self.zoom) { canvas = true }
    }

    /// A focus block ended while this chat shows: if the session has cards in the block, zoom out and replay them
    /// one by one, then the banner. Otherwise nothing: the dock already offers the break.
    private func blockEnded(_ key: String, _ last: LastBlock) {
        guard last.kind == "focus", last.outcome == "completed" else { return }
        replaying?.cancel()
        replaying = Task {
            guard let d = await board.call("focus.review", ReviewArgs(block: last.id), as: ReviewDigest.self) else { return }
            let thread = fights.thread(key), ids = Review.replay(thread.route, d)
            guard !ids.isEmpty, !Task.isCancelled else { return }
            review = (d, ids, reduceMotion ? ids.count : 0)
            toCanvas(thread)
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .milliseconds(600))
            while !Task.isCancelled, let r = review, r.lit < ids.count {
                review?.lit = r.lit + 1
                try? await Task.sleep(for: .seconds(Review.step))
            }
        }
    }

    private func endReview() { replaying?.cancel(); review = nil }

    /// Canvas to chat, landing on the card's message: older pages load until it is there (or the nearest turn will do).
    private func toChat(_ key: String, _ thread: ThreadModel, _ node: String?) {
        Task {
            if let node, let turn = RouteJump.turn(of: node, in: thread.route) { await fights.load(key, through: turn) }
            let id = node.flatMap { RouteJump.message(for: $0, in: thread.route, loaded: thread.turns.map(\.id)) }
            withAnimation(Self.zoom) { canvas = false }
            focused = true
            // the list scrolls to the end as it opens; the jump comes after
            guard let id else { return }
            try? await Task.sleep(for: .milliseconds(700))
            jump = ThreadJump(id: id, seq: (jump?.seq ?? 0) + 1)
        }
    }

    /// Opens another session's chat (a branch, or the one this branched from).
    private func open(_ key: String) {
        fights.target = key
        withAnimation(Self.zoom) { canvas = false }
    }

    /// Branch from a turn: the daemon starts a child session from the route up to there, and its chat opens.
    private func branch(_ key: String, _ turn: Int) {
        Task { if let child = await fights.branch(key, turn: turn) { open(child) } }
    }

    /// A new note starts pinned, so it has a tab (and a popover) to live in.
    private func addNote(_ key: String) async {
        guard let n = await fights.note(key, "note.add", NoteArgs(key: key)) else { return }
        await fights.note(key, "note.pin", NoteArgs(id: n.id, pinned: true))
        openNote = n.id
    }

    /// The post-it of note `id`, read live from the thread so edits show at once.
    @ViewBuilder private func postIt(_ id: Int, _ key: String, _ thread: ThreadModel) -> some View {
        if let n = thread.notes.first(where: { $0.id == id }) {
            PostItView(note: n, title: $draft, act: { name, args in Task { await fights.note(key, name, args) } }, close: { openNote = nil })
        }
    }

    private func pin(_ p: AnswerPin) -> some View {
        HStack(spacing: 8) {
            Text("↳ \(skin.wording.answering) \(p.number) · ").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.boss)
            Text(p.question).font(skin.font(.body, 12)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Button { ui.answering = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).padding(4) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.boss.opacity(0.12)).overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(skin.ink.boss.opacity(0.4))))
        .padding(.horizontal, 16).padding(.top, 8)
    }

    // MARK: actions

    private func working(_ key: String) -> Bool {
        guard let m = fights.boss(key) else { return false }
        return Face(card: m.boss.session, view: fights.session(key)?.view).state == .working
    }

    private func send(_ s: String, to key: String) {
        let message = ui.answering.flatMap { $0.key == key ? Answering.compose(question: $0.question, reply: s) : nil } ?? s
        ui.answering = nil
        latest += 1
        Task { await fights.prompt(key, message) }
    }

    /// The empty state's first message: files a task and opens its session here.
    private func start(_ s: String) {
        guard !starting else { return }
        starting = true
        Task {
            if let id = await fights.startTask(prompt: s, project: nil), let k = fights.fight(id: id)?.keys.first {
                fights.target = k
                fresh = false
            } else {
                text = s
            }
            starting = false
        }
    }
}

/// The route as small marks: a dot for each thing you said, a diamond for each gate, joined by short lines. Hover
/// shows the time and text; a click hands the item to `pick`.
private struct RouteStripView: View {
    @Environment(\.skin) private var skin
    let items: [RouteStrip.Item]
    let pick: (RouteStrip.Item) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Rectangle().fill(skin.ink.primary.opacity(0.35)).frame(width: 10, height: 1.5) }
                    Button { pick(item) } label: { mark(item.kind).frame(width: 14, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help(tip(item)).opacity(item.inherited ? 0.35 : 1)
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(maxWidth: 360).fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private func mark(_ kind: RouteStrip.Item.Kind) -> some View {
        switch kind {
        case .say: Circle().fill(skin.ink.primary).frame(width: 7, height: 7)
        case .gate: Rectangle().fill(skin.ink.primary).frame(width: 8, height: 8).rotationEffect(.degrees(45))
        }
    }

    private func tip(_ item: RouteStrip.Item) -> String {
        let time = Formatting.timestamp(item.at).map { $0.formatted(.dateTime.hour().minute()) } ?? ""
        return time + " · " + String(item.text.prefix(200))
    }
}
