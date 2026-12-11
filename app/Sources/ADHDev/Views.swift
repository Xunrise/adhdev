import AppKit
import ADHDevCore
import SwiftUI

struct Dash: View {
    @Environment(\.skin) private var skin
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store

    var body: some View {
        Group {
            // The battle fills the window; everything else lives under the top bar and beside the sidebar.
            if case .battle(let id) = nav.screen {
                BattleScreen(fightID: id)
                    .transition(.asymmetric(insertion: .scale(scale: 1.08).combined(with: .opacity), removal: .opacity))
            } else {
                shell
            }
        }
        .background(skin.ink.bg)
        .foregroundColor(skin.ink.ink)
        .overlay(LevelUpBanner())
        .overlay(RoundSummaryOverlay())
        .overlay(alignment: .bottom) { UndoToast().padding(20) }
        .overlay(KeysOverlay())
        .overlay(QuickPicker())
        .overlay(SwitcherHUD())
        .sheet(isPresented: Bindable(nav).composing) { NewTaskSheet() }
    }

    private var shell: some View {
        VStack(spacing: 0) {
            TopBar().padding(.horizontal, 20).padding(.vertical, 14)
            Divider().overlay(skin.ink.ink.opacity(0.1))
            HStack(spacing: 0) {
                Sidebar().frame(width: 220)
                Divider().overlay(skin.ink.ink.opacity(0.1))
                // Hand-off: the new view springs up into place while the old one fades out.
                content
                    .compositingGroup()  // fade/scale one flattened layer instead of every glow inside it
                    .id(nav.screen)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.96, anchor: .top).combined(with: .opacity).combined(with: .offset(y: 14)),
                        removal: .scale(scale: 1.015).combined(with: .opacity)))
            }
        }
        .transition(.opacity)
    }

    /// A single-project account is one entity: its click opens the project.
    @ViewBuilder private func clientScreen(_ name: String) -> some View {
        if let a = store.board?.accounts.first(where: { $0.name == name }), Flat.isSingle(a) {
            ProjectScreen(account: a.name, project: a.projects[0].name, flat: true)
        } else {
            AccountScreen(account: name)
        }
    }

    @ViewBuilder private var content: some View {
        switch nav.screen {
        case .home: HomeView()
        case .history: HistoryScreen()
        case .day(let d): DayScreen(day: d)
        case .focus: FocusPage()
        case .prep: PrepScreen()
        case .now: ListScreen(sections: store.nowSections, showWhere: true)
        case .client(let name): clientScreen(name)
        case .project(let a, let p): ProjectScreen(account: a, project: p, flat: false)
        case .task(let ref): TaskScreen(ref: ref)
        case .tickets: TicketsScreen()
        case .workbench(let t): WorkbenchScreen(ticket: t)
        case .settings: SettingsScreen()
        case .battle: EmptyView()  // shown by `body`
        case .chat(let id): ChatScreen(fight: id)
        }
    }
}

struct Sidebar: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav
    @Namespace private var selection
    /// The account being renamed inline, and the name typed so far.
    @State private var renaming: String?
    @State private var nameDraft = ""
    @FocusState private var renameFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            entry(.home, skin.cased("Home"), skin.ink.primary, symbol: "square.grid.2x2.fill")
            entry(.chat(nil), skin.cased("Chat"), skin.ink.primary, symbol: "bubble.left.fill")
            entry(.focus, skin.cased("Focus"), skin.ink.good, symbol: "timer")
            entry(.now, skin.cased("Now"), skin.ink.ink, open: store.nowOpen, late: store.nowOverdue)
            entry(.tickets, skin.cased("Tickets"), skin.ink.ink, symbol: "rectangle.split.3x1.fill")
            entry(.workbench(nil), skin.cased("Workbench"), skin.ink.ink, symbol: "chevron.left.forwardslash.chevron.right")
            Divider().overlay(skin.ink.ink.opacity(0.1)).padding(.vertical, 6)
            ForEach(store.board?.accounts ?? []) { accountRow($0) }
            if !store.recent.isEmpty { recent }
            Spacer()
            entry(.settings, skin.cased("Settings"), skin.ink.ink, symbol: "gearshape.fill")
            NavButton(label: "+ New task") { nav.composing = true }.frame(maxWidth: .infinity)
        }
        .padding(10)
        .background(skin.ink.shade.opacity(0.3))
    }

    /// Tasks opened or worked on lately; up to `recentVisible` rows (fewer when the window is short), then it scrolls.
    private var recent: some View {
        let rowHeight = 34.0
        return VStack(alignment: .leading, spacing: 2) {
            Divider().overlay(skin.ink.ink.opacity(0.1)).padding(.vertical, 6)
            Text(skin.cased("Recent")).font(skin.font(.label, 10, .bold)).opacity(skin.dim(0.5)).padding(.horizontal, 10).padding(.bottom, 2)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.recent) { e in
                            entry(.task(e.id), e.item.title, skin.account(store.hex(account: e.account)), symbol: "clock.arrow.circlepath")
                                .id(e.id)
                        }
                    }
                }
                .frame(maxHeight: rowHeight * Double(min(store.recent.count, Tuning.Feedback.recentVisible)))
                .onChange(of: nav.sidebarPick) { _, pick in
                    if case .task(let ref)? = pick { withAnimation { proxy.scrollTo(ref) } }
                }
            }
        }
    }

    // MARK: Accounts

    @ViewBuilder private func accountRow(_ a: Account) -> some View {
        if renaming == a.name {
            renameField(a)
        } else {
            entry(.client(a.name), a.title, skin.account(a.color), open: a.counts.open, late: a.counts.overdue)
                .simultaneousGesture(TapGesture(count: 2).onEnded { startRename(a) })
                .contextMenu { menu(a) }
        }
    }

    @ViewBuilder private func menu(_ a: Account) -> some View {
        Button("Open") { nav.go(.client(a.name)) }
        Button("Manage…") { nav.manageOnOpen = true; nav.go(.client(a.name)) }
        Divider()
        Button("Rename") { startRename(a) }
        Menu("Colour") {
            ForEach(Array(zip(SettingKey.palette, SettingKey.paletteNames)), id: \.0) { hex, name in
                let on = a.color?.lowercased() == hex
                Button { Task { _ = await store.updateAccount(a.name, ["color": .string(hex)]) } } label: {
                    Label { Text((on ? "✓ " : "") + name) } icon: { Image(nsImage: Self.swatch(hex)) }
                }
            }
        }
        Divider()
        Button("New task in account…") { nav.composeAccount = a.name; nav.composing = true }
        Button("Copy name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a.title, forType: .string) }
    }

    /// A small round swatch of an account colour for the menu (not a template, so the menu keeps its colour).
    private static func swatch(_ hex: String) -> NSImage {
        let img = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in
            (NSColor(Color(hex: hex) ?? .clear)).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    private func startRename(_ a: Account) {
        nameDraft = a.title
        renaming = a.name
        Task { renameFocus = true }
    }

    /// Enter or losing focus commits; esc cancels. Empty (or the original name) clears the display name.
    private func commitRename(_ a: Account) {
        guard renaming == a.name else { return }
        renaming = nil
        let v = nameDraft.trimmingCharacters(in: .whitespaces)
        let new: String? = v.isEmpty || v == a.name ? nil : v
        guard new != (a.displayName.flatMap { $0.isEmpty ? nil : $0 }) else { return }
        Task { _ = await store.updateAccount(a.name, ["display_name": new.map(JSONValue.string) ?? .null]) }
    }

    private func renameField(_ a: Account) -> some View {
        HStack(spacing: 8) {
            Circle().fill(skin.account(a.color)).frame(width: 8, height: 8)
            TextField("Name", text: $nameDraft).textFieldStyle(.plain).font(skin.font(.label, 12, .heavy)).focused($renameFocus)
                .onSubmit { commitRename(a) }
                .onKeyPress(.escape) { renaming = nil; return .handled }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.08)).overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(skin.ink.primary.opacity(0.6))))
        .onChange(of: renameFocus) { _, f in if !f { commitRename(a) } }
    }

    private func entry(_ target: Screen, _ label: String, _ color: Color, symbol: String? = nil, open: Int? = nil, late: Int = 0) -> some View {
        // HOME stays lit on its Day and History pages.
        var on = nav.screen == target
        if target == .home, case .day = nav.screen { on = true }
        if target == .home, nav.screen == .history { on = true }
        if case .client(let a) = target, case .project(let b, _) = nav.screen, a == b { on = true }
        if case .workbench = target, case .workbench = nav.screen { on = true }
        return JuicyButton(color: color, lift: 1.04, radius: 8, fireOnPress: true, action: { nav.go(target) }) {
            HStack {
                if let symbol {
                    Image(systemName: symbol).font(skin.font(.body, 10)).foregroundColor(color).glow(color, on ? 6 : 0)
                } else {
                    Circle().fill(color).frame(width: 8, height: 8).glow(color, on ? 6 : 0)
                }
                Text(label).font(skin.font(.label, 12, on ? .heavy : .medium)).lineLimit(1)
                Spacer()
                if late > 0 { Text("\(late)").font(skin.font(.label, 10, .bold)).foregroundColor(skin.ink.danger) }
                if let open { Text("\(open)").font(skin.font(.label, 10)).opacity(skin.dim(0.5)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background {
                // One highlight that springs from the old entry to the new one.
                if on { RoundedRectangle(cornerRadius: skin.r(8)).fill(color.opacity(0.15)).matchedGeometryEffect(id: "selection", in: selection) }
            }
            .animation(.spring(response: Tuning.Juice.selectionResponse, dampingFraction: Tuning.Juice.selectionDamping), value: on)
            .contentShape(Rectangle())
        }
        .keySelected(nav.pane == .sidebar && nav.sidebarPick == target, radius: 8)
    }
}

struct TopBar: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav

    var body: some View {
        // The stats go first when the bar runs out of room (fight cards, round controls and the pomodoro stay).
        ViewThatFits(in: .horizontal) {
            bar(stats: true)
            bar(stats: false)
        }
    }

    private func bar(stats: Bool) -> some View {
        let s = store.board?.stats
        return HStack(spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(skin.cased(skin.wording.levelShort) + " \(s?.level ?? 1)").font(skin.font(.numeral, 26, .black)).fixedSize()
                    .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: s?.level)
                VStack(alignment: .leading, spacing: 4) {
                    let barWidth = 180.0
                    Capsule().fill(skin.ink.ink.opacity(0.1))
                        .frame(width: barWidth, height: 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient(colors: [skin.ink.primary, skin.ink.xp], startPoint: .leading, endPoint: .trailing))
                                .frame(width: barWidth * (s?.levelProgress ?? 0))
                                .glow(skin.ink.primary, 6)
                        }
                        .animation(.spring(response: 0.6, dampingFraction: 0.6), value: s?.xpInto)
                    Text(skin.wording.xpOf(s?.xpInto ?? 0, s?.xpNext ?? 100)).font(skin.font(.label, 10)).opacity(skin.dim(0.6)).lineLimit(1).fixedSize()
                }
            }
            if stats {
                stat("🔥", Formatting.days(s?.streak ?? 0))
                stat("⚡", "\(s?.doneToday ?? 0) today")
                stat("◉", "\(s?.focusToday ?? 0) focus")
            }
            if let e = store.error { Text(e).font(.caption).foregroundColor(skin.ink.danger).lineLimit(1) }
            Spacer()
            searchPill
            FightCards()
            RoundControls()
            FocusDock()
            SkinToggle()
        }
    }

    /// Opens the ⌘K picker, and says it exists.
    private var searchPill: some View {
        Button { nav.picking = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Search")
                Spacer(minLength: 16)
                Text("⌘K").font(skin.font(.code, 11, .semibold)).opacity(skin.dim(0.6))
            }
            .font(skin.font(.label, 12, .medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(width: 170)
            .background(Capsule().fill(skin.ink.ink.opacity(0.06)).overlay(Capsule().stroke(skin.ink.ink.opacity(0.12))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(skin.dim(0.8))
        .help("Jump to a task, client, day or screen (⌘K)")
    }

    private func stat(_ icon: String, _ label: String) -> some View {
        Text("\(icon) \(label)").font(skin.font(.label, 13, .semibold))
            .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: label)
    }
}

struct LevelUpBanner: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @State private var shown = false

    var body: some View {
        ZStack {
            if shown {
                skin.ink.shade.opacity(0.6).ignoresSafeArea().transition(.opacity)
                Text(skin.cased(skin.wording.level) + " \(store.board?.stats.level ?? 1)").font(skin.font(.numeral, 64, .black))
                    .foregroundStyle(LinearGradient(colors: [skin.ink.primary, skin.ink.xp, skin.ink.hp], startPoint: .leading, endPoint: .trailing))
                    .glow(skin.ink.xp, 30)
                    .transition(.scale(scale: 1.4).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .task(id: store.levelUps) {
            guard store.levelUps > 0, Prefs.bool(Prefs.Key.levelBanner) else { return }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.5)) { shown = true }
            try? await Task.sleep(for: .seconds(Tuning.Feedback.levelUpBanner))
            withAnimation(.easeOut(duration: 0.3)) { shown = false }
        }
    }
}
