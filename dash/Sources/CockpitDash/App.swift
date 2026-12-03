import DashCore
import SwiftUI

@main
struct CockpitDashApp: App {
    @State private var store: BoardStore
    @State private var fights: FightStore
    @State private var rounds: RoundStore
    @State private var nav: Navigator
    @State private var clock = Clock()
    @AppStorage(Prefs.Key.skin) private var skinID = SkinID.neon.rawValue

    init() {
        Prefs.register()
        let board = BoardStore(), nav = Navigator()
        let fights = FightStore(board: board)
        _store = State(initialValue: board)
        _fights = State(initialValue: fights)
        _nav = State(initialValue: nav)
        _rounds = State(initialValue: RoundStore(board: board, fights: fights, nav: nav))
    }

    private var skin: Skin { Skin.of(SkinID(rawValue: skinID) ?? .neon) }

    var body: some Scene {
        WindowGroup("Cockpit") {
            Dash()
                .environment(store).environment(fights).environment(rounds).environment(nav).environment(clock)
                .frame(minWidth: 1100, minHeight: 720)
                .environment(\.skin, skin)
                .preferredColorScheme(skin.colorScheme)
                .task { await store.run() }
                .task { await fights.run() }
                .task { await clock.run() }
                .task { await rounds.run() }
                #if DEBUG
                .task { try? await Task.sleep(for: .seconds(1)); DebugHooks.install(nav: nav) }
                #endif
                .onAppear {
                    // In a fight a swipe switches target instead of navigating.
                    Swipe.install { dir in
                        if case .battle = nav.screen { fights.cycleTarget(by: -dir) } else { nav.swipe(dir) }
                    }
                    Keys.install(nav: nav, clients: { store.board?.accounts.map(\.name) ?? [] },
                                 today: { store.charts?.today ?? store.board?.today ?? "" })
                }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { nav.go(.settings) }.keyboardShortcut(",")
            }
            CommandGroup(after: .sidebar) {
                Button("Quick Open…") { nav.composing = false; nav.picking.toggle() }.keyboardShortcut("k")
                Button("Keyboard Shortcuts") { nav.showKeys.toggle() }
            }
            // ⌘M mutes instead of minimizing; Minimize and Zoom stay in the Window menu without a shortcut.
            CommandGroup(replacing: .windowSize) {
                Button("Minimize") { NSApp.keyWindow?.miniaturize(nil) }
                Button("Zoom") { NSApp.keyWindow?.zoom(nil) }
                Divider()
                Button("Mute Sounds") { nav.flash = Sound.toggleMaster() }.keyboardShortcut("m")
            }
        }
    }
}
