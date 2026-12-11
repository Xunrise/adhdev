import ADHDevCore
import SwiftUI

private typealias R = Tuning.Reader

/// Focus mode as a boss fight. The fight runs in the daemon; leaving the screen does not stop it.
///
/// Layout: top bar; three columns (side 260 | stage | Reader 440); the permission strip when the target asks;
/// the bottom bar. Reading mode hides the side column, narrows the stage to a strip of stacked bosses and gives the
/// Reader the rest. The root is the "fight" coordinate space: a full-screen overlay draws letters, sparks and pops in
/// it, so they start at the input and cross the columns.
struct BattleScreen: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    let fightID: Int
    @State private var battle = Battle()
    @State private var ui = FightUI()
    @State private var text = ""
    @State private var ticket: TicketInfo?
    @State private var lastEscape = Date.distantPast
    @AppStorage("fight.readerTab") private var tabRaw = ReaderTab.thread.rawValue
    @AppStorage(Prefs.Key.readerClean) private var clean = true
    @FocusState private var focus: FightFocus?

    private var tab: Binding<ReaderTab> { Binding(get: { ReaderTab(rawValue: tabRaw) ?? .thread }, set: { tabRaw = $0.rawValue }) }

    var body: some View {
        let fight = fights.fight(id: fightID)
        let keys = fight?.keys ?? []
        let target = fights.target.flatMap { keys.contains($0) ? $0 : nil } ?? keys.first
        let reading = ui.reading
        VStack(spacing: 0) {
            BattleTopBar(keys: keys, target: target, leave: leave)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
            HStack(spacing: 12) {
                if !reading {
                    BattleSide(key: target, ticket: ticket) { tab.wrappedValue = .ticket }
                        .frame(width: R.sideWidth)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                StageView(keys: keys, battle: battle, target: target, ui: ui, readerTab: tab.wrappedValue)
                    .frame(minWidth: reading ? Tuning.Stage.stripMaxWidth : 0, maxWidth: reading ? Tuning.Stage.stripMaxWidth : .infinity)
                Reader(key: target, keys: keys, ui: ui, tab: tab, ticket: ticket.flatMap { $0.detail.key == target ? $0 : nil }, focus: $focus,
                       answer: { n, q in answer(n, q, key: target) }, quote: quote, escape: escape)
                    .frame(minWidth: reading ? 0 : R.width, maxWidth: reading ? .infinity : R.width)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: reading)
            if let target { PermissionStrip(key: target).padding(.top, 8) }
            BottomBar(text: $text, battle: battle, ui: ui, keys: keys, target: target, focus: $focus, escape: escape)
        }
        .background(skin.ink.stage)
        .foregroundColor(skin.ink.ink)
        .coordinateSpace(name: "fight")
        .overlay { FXHost(battle: battle) }
        .overlay { BattleToasts(battle: battle) }
        .overlay { EdgeFlash(battle: battle) }
        .background { shortcuts(target: target) }
        .background { NeedsReminder(keys: keys) }
        .background { TicketLoader(key: target) { ticket = $0 } }
        .watchSessions(keys)
        .task(id: target) { if let t = target { await fights.loadThread(t) } }
        .onAppear { enter() }
        .onChange(of: skin.id, initial: true) { battle.skin = skin }
        .onDisappear { fights.leaveBattle(); fights.onEvents = nil }
        .onChange(of: keys) { _, k in
            if fights.loaded, k.isEmpty { nav.go(.home) }
            if fights.target == nil || !k.contains(fights.target ?? "") { fights.target = k.first }
        }
        .onChange(of: fights.loaded) { _, loaded in if loaded, fights.fight(id: fightID) == nil { nav.go(.home) } }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: target)
    }

    private func enter() {
        fights.enterBattle(fightID)
        if fights.target == nil || fights.fight(id: fightID)?.keys.contains(fights.target ?? "") != true { fights.target = fights.fight(id: fightID)?.keys.first }
        fights.onEvents = { [weak battle, weak fights] key, events in
            guard let battle, let fights, let card = fights.boss(key)?.boss.session else { return }
            let face = Face(card: card, view: fights.session(key)?.view)
            battle.handle(key, events, isTarget: key == fights.target, look: BossLook.of(face.state), spoken: Dialogue.text(face).count)
        }
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["ADHDEV_READING"] == "1" { ui.reading = true }
        battle.forceHover = env["ADHDEV_HOVER"]
        if let k = env["ADHDEV_TARGET"] { fights.target = k }
        #endif
    }

    // MARK: keys

    /// Hidden buttons carry the shortcuts: keyboardShortcut only fires on a real Button, and works while a field has focus.
    private func shortcuts(target: String?) -> some View {
        Group {
            Button("", action: escape).keyboardShortcut(.cancelAction)
            Button("") { tab.wrappedValue = .ticket }.keyboardShortcut("i", modifiers: .command)
            Button("") { Sound.click(); withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { clean.toggle() } }.keyboardShortcut(.tab, modifiers: .control)
            Button("") { tab.wrappedValue = .thread; ui.searching = true; focus = .search }.keyboardShortcut("f", modifiers: .command)
        }
        .opacity(0).allowsHitTesting(false)
    }

    /// One Esc, one layer (`EscapeLayer`); typed text stays. Both the field and the shortcut can see the same press.
    private func escape() {
        guard Date().timeIntervalSince(lastEscape) > 0.1 else { return }
        lastEscape = Date()
        let target = fights.target
        switch EscapeLayer.next(searchOpen: ui.searching, answerPinned: ui.answering?.key == target, reading: ui.reading) {
        case .closeSearch: ui.searching = false; ui.query = ""; focus = .input
        case .clearAnswer: ui.answering = nil
        case .exitReading: ui.reading = false
        case .leave: leave()
        }
    }

    private func answer(_ n: Int, _ question: String, key: String?) {
        guard let key else { return }
        ui.answering = AnswerPin(key: key, number: n, question: question)
        focus = .input
    }

    private func quote(_ t: String) {
        text = Quote.insert(t, into: text)
        focus = .input
    }

    private func leave() { Sound.release(0.4); nav.go(.home) }
}

/// Replays the attack sound every `motion.needsRepeat` seconds while any boss needs you. Reads the bosses itself, so
/// the screen does not redraw for them.
private struct NeedsReminder: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(\.scenePhase) private var phase
    let keys: [String]

    var body: some View {
        let needs = keys.contains { fights.boss($0)?.boss.session.state == .needs }
        Color.clear.frame(width: 0, height: 0)
            .task(id: needs) {
                guard needs else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(skin.motion.needsRepeat))
                    if phase == .active, !Task.isCancelled { Sound.attack() }
                }
            }
    }
}

/// Loads the target's ticket, again when the board changes. Reads the board itself, so the screen does not redraw for it.
private struct TicketLoader: View {
    @Environment(BoardStore.self) private var store
    let key: String?
    let loaded: (TicketInfo?) -> Void

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: "\(key ?? "")#\(store.board?.rev ?? "")") {
                guard let key else { return loaded(nil) }
                let t = await store.ticket(key)
                guard !Task.isCancelled else { return }
                loaded(t.map(TicketInfo.init))
            }
    }
}
