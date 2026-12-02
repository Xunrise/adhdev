import SwiftUI

@main
struct CockpitDashApp: App {
    @State private var store: BoardStore
    @State private var fights: FightStore
    @State private var nav = Navigator()
    @State private var clock = Clock()

    init() {
        let board = BoardStore()
        _store = State(initialValue: board)
        _fights = State(initialValue: FightStore(board: board))
    }

    var body: some Scene {
        WindowGroup("Cockpit") {
            Dash()
                .environment(store).environment(fights).environment(nav).environment(clock)
                .frame(minWidth: 1100, minHeight: 720)
                .preferredColorScheme(.dark)
                .task { await store.run() }
                .task { await fights.run() }
                .task { await clock.run() }
                .onAppear {
                    // In a fight a swipe switches target instead of navigating.
                    Swipe.install { dir in
                        if case .battle = nav.screen { fights.cycleTarget(by: -dir) } else { nav.swipe(dir) }
                    }
                }
        }
    }
}
