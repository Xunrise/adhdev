import AppKit
import ADHDevCore
import SwiftUI

/// The screens from before the shell, shown under it until they move into the units (story 10): a back row and the
/// old top bar (level, fights, round and focus controls) above the screen itself. Reached from the board's Screens list.
struct LegacyScreen: View {
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { nav.go(.workbench(nil)) } label: {
                    HStack(spacing: 6) { Kbd("⌘1"); Text("Board") }.font(Skin.caption).foregroundStyle(Skin.dim)
                }
                .buttonStyle(.plain)
                TopBar()
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Rectangle().fill(Skin.line).frame(height: 1)
            content.id(nav.screen).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        case .history: HistoryScreen()
        case .day(let d): DayScreen(day: d)
        case .focus: FocusPage()
        case .prep: PrepScreen()
        case .now: ListScreen(sections: store.nowSections, showWhere: true)
        case .client(let name): clientScreen(name)
        case .project(let a, let p): ProjectScreen(account: a, project: p, flat: false)
        case .task(let ref): TaskScreen(ref: ref)
        case .tickets: TicketsScreen()
        case .settings: SettingsScreen()
        case .chat(let id): ChatScreen(fight: id)
        case .home: HomeView()
        case .workbench, .battle: EmptyView()  // shown by `Shell`
        }
    }
}

struct TopBar: View {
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
                Text((Skin.wording.levelShort).uppercased() + " \(s?.level ?? 1)").font(Skin.mono(26, .black)).fixedSize()
                    .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: s?.level)
                VStack(alignment: .leading, spacing: 4) {
                    let barWidth = 180.0
                    Capsule().fill(Skin.ink.opacity(0.1))
                        .frame(width: barWidth, height: 8)
                        .overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient(colors: [Skin.blue, Skin.purple], startPoint: .leading, endPoint: .trailing))
                                .frame(width: barWidth * (s?.levelProgress ?? 0))
                                .glow(Skin.blue, 6)
                        }
                        .animation(.spring(response: 0.6, dampingFraction: 0.6), value: s?.xpInto)
                    Text(Skin.wording.xpOf(s?.xpInto ?? 0, s?.xpNext ?? 100)).font(Skin.sans(10)).opacity(0.6).lineLimit(1).fixedSize()
                }
            }
            if stats {
                stat("🔥", Formatting.days(s?.streak ?? 0))
                stat("⚡", "\(s?.doneToday ?? 0) today")
                stat("◉", "\(s?.focusToday ?? 0) focus")
            }
            if let e = store.error { Text(e).font(Skin.caption).foregroundColor(Skin.red).lineLimit(1) }
            Spacer()
            searchPill
            FightCards()
            RoundControls()
            FocusDock()
        }
    }

    /// Opens the ⌘K picker, and says it exists.
    private var searchPill: some View {
        Button { nav.picking = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text("Search")
                Spacer(minLength: 16)
                Text("⌘K").font(Skin.mono(11, .semibold)).opacity(0.6)
            }
            .font(Skin.sans(12, .medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(width: 170)
            .background(Capsule().fill(Skin.ink.opacity(0.06)).overlay(Capsule().stroke(Skin.ink.opacity(0.12))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(0.8)
        .help("Jump to a task, client, day or screen (⌘K)")
    }

    private func stat(_ icon: String, _ label: String) -> some View {
        Text("\(icon) \(label)").font(Skin.sans(13, .semibold))
            .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: label)
    }
}

struct LevelUpBanner: View {
    @Environment(BoardStore.self) private var store
    @State private var shown = false

    var body: some View {
        ZStack {
            if shown {
                Skin.card.opacity(0.6).ignoresSafeArea().transition(.opacity)
                Text((Skin.wording.level).uppercased() + " \(store.board?.stats.level ?? 1)").font(Skin.mono(64, .black))
                    .foregroundStyle(LinearGradient(colors: [Skin.blue, Skin.purple, Skin.red], startPoint: .leading, endPoint: .trailing))
                    .glow(Skin.purple, 30)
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
