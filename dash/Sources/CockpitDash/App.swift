import SwiftUI

@main
struct CockpitDashApp: App {
    @State private var store = BoardStore()
    @State private var nav = Navigator()
    @State private var clock = Clock()

    var body: some Scene {
        WindowGroup("Cockpit") {
            Dash()
                .environment(store).environment(nav).environment(clock)
                .frame(minWidth: 1100, minHeight: 720)
                .preferredColorScheme(.dark)
                .task { await store.run() }
                .task { await clock.run() }
                .onAppear { Swipe.install { nav.swipe($0) } }
        }
    }
}
