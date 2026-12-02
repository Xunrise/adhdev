import DashCore
import SwiftUI

struct Dash: View {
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
        .background(Neon.bg)
        .foregroundColor(.white)
        .overlay(LevelUpBanner())
        .overlay(RoundSummaryOverlay())
        .overlay(alignment: .bottom) { UndoToast().padding(20) }
        .sheet(isPresented: Bindable(nav).composing) { NewTaskSheet() }
    }

    private var shell: some View {
        VStack(spacing: 0) {
            TopBar().padding(.horizontal, 20).padding(.vertical, 14)
            Divider().overlay(.white.opacity(0.1))
            HStack(spacing: 0) {
                Sidebar().frame(width: 220)
                Divider().overlay(.white.opacity(0.1))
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

    @ViewBuilder private var content: some View {
        switch nav.screen {
        case .home: HomeView()
        case .history: HistoryScreen()
        case .day(let d): DayScreen(day: d)
        case .focus: FocusPage()
        case .prep: PrepScreen()
        case .now: ListScreen(sections: store.nowSections, showWhere: true)
        case .client(let name): ListScreen(sections: store.clientSections[name] ?? [], showWhere: false)
        case .task(let ref): TaskScreen(ref: ref)
        case .settings: SettingsScreen()
        case .battle: EmptyView()  // shown by `body`
        }
    }
}

struct Sidebar: View {
    @Environment(BoardStore.self) private var store
    @Environment(Navigator.self) private var nav

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            entry(.home, "HOME", .cyan, symbol: "square.grid.2x2.fill")
            entry(.focus, "FOCUS", .green, symbol: "timer")
            entry(.now, "NOW", .white, open: store.nowOpen, late: store.nowOverdue)
            Divider().overlay(.white.opacity(0.1)).padding(.vertical, 6)
            ForEach(store.board?.accounts ?? []) { a in
                entry(.client(a.name), a.name, Neon.color(a), open: a.counts.open, late: a.counts.overdue)
            }
            Spacer()
            entry(.settings, "SETTINGS", .white, symbol: "gearshape.fill")
            NavButton(label: "+ NEW TASK") { nav.composing = true }.frame(maxWidth: .infinity)
        }
        .padding(10)
        .background(Color.black.opacity(0.3))
    }

    private func entry(_ target: Screen, _ label: String, _ color: Color, symbol: String? = nil, open: Int? = nil, late: Int = 0) -> some View {
        // HOME stays lit on its Day and History pages.
        var on = nav.screen == target
        if target == .home, case .day = nav.screen { on = true }
        if target == .home, nav.screen == .history { on = true }
        return JuicyButton(color: color, lift: 1.04, radius: 8, action: { nav.go(target) }) {
            HStack {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10)).foregroundColor(color).shadow(color: color, radius: on ? 6 : 0)
                } else {
                    Circle().fill(color).frame(width: 8, height: 8).shadow(color: color, radius: on ? 6 : 0)
                }
                Text(label).font(.system(size: 12, weight: on ? .heavy : .medium, design: .monospaced))
                Spacer()
                if late > 0 { Text("\(late)").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(Neon.red) }
                if let open { Text("\(open)").font(.system(size: 10, design: .monospaced)).opacity(0.5) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? color.opacity(0.15) : .clear))
            .contentShape(Rectangle())
        }
    }
}

struct TopBar: View {
    @Environment(BoardStore.self) private var store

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
                Text("LV \(s?.level ?? 1)").font(.system(size: 26, weight: .black, design: .monospaced)).fixedSize()
                    .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: s?.level)
                VStack(alignment: .leading, spacing: 4) {
                    let barWidth = 180.0
                    Capsule().fill(.white.opacity(0.1))
                        .frame(width: barWidth, height: 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient(colors: [.cyan, .purple], startPoint: .leading, endPoint: .trailing))
                                .frame(width: barWidth * (s?.levelProgress ?? 0))
                                .shadow(color: .cyan, radius: 6)
                        }
                        .animation(.spring(response: 0.6, dampingFraction: 0.6), value: s?.xpInto)
                    Text("\(s?.xpInto ?? 0) / \(s?.xpNext ?? 100) XP").font(.system(size: 10, design: .monospaced)).opacity(0.6)
                }
            }
            if stats {
                stat("🔥", Formatting.days(s?.streak ?? 0))
                stat("⚡", "\(s?.doneToday ?? 0) today")
                stat("◉", "\(s?.focusToday ?? 0) focus")
            }
            if let e = store.error { Text(e).font(.caption).foregroundColor(Neon.red).lineLimit(1) }
            Spacer()
            FightCards()
            RoundControls()
            FocusDock()
        }
    }

    private func stat(_ icon: String, _ label: String) -> some View {
        Text("\(icon) \(label)").font(.system(size: 13, weight: .semibold, design: .monospaced))
            .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: label)
    }
}

struct LevelUpBanner: View {
    @Environment(BoardStore.self) private var store
    @State private var shown = false

    var body: some View {
        ZStack {
            if shown {
                Color.black.opacity(0.6).ignoresSafeArea().transition(.opacity)
                Text("LEVEL \(store.board?.stats.level ?? 1)").font(.system(size: 64, weight: .black, design: .monospaced))
                    .foregroundStyle(LinearGradient(colors: [.cyan, .purple, .pink], startPoint: .leading, endPoint: .trailing))
                    .shadow(color: .purple, radius: 30)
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
