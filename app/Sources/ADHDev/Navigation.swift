import AppKit
import ADHDevCore
import Observation
import SwiftUI

enum Screen: Hashable {
    case home, focus, now, history
    /// Manage tickets and projects: board and list.
    case tickets
    /// Prep the next round: pick bosses, quest giver, round length.
    case prep
    /// One local day, `YYYY-MM-DD`.
    case day(String)
    /// An account: its projects table, or the project itself for a single-project account.
    case client(String)
    /// One board project of an account.
    case project(String, String)
    /// The task view of a board ref (`adhd:KEY` or `source:ext_id`).
    case task(String)
    /// A fight, by id.
    case battle(Int)
    /// The chat: a fight's session, or (nil) the one last opened.
    case chat(Int?)
    case settings
    /// A ticket's workbench: its repo's files in an editor, with runs. Nil asks for a ticket.
    case workbench(String?)
}

struct ListCommand: Equatable {
    /// `search` is `/` (focus the list's filter), `cancel` is esc (drop it).
    /// `local` is a key meant for the Prep column that has the keyboard (see `Keys`).
    enum Action: Equatable { case move(ListNav.Move), open, search, cancel, local(String) }
    let action: Action
    let seq: Int
}

enum Pane { case sidebar, main }

enum PrepColumn: CaseIterable { case pick, lineup, round }

struct Flash: Equatable {
    let symbol: String
    let text: String
    let id = UUID()
}

/// Current screen plus back/forward history. Every screen change, from a click or a swipe, hands off with the
/// same spring.
@MainActor @Observable
final class Navigator {
    private(set) var screen: Screen = .home
    /// The new-task sheet.
    var composing = false
    /// The ⌘K quick picker.
    var picking = false
    /// A Manage overlay is open: the normal-mode keys stay off so typing and esc reach it.
    var managing = false
    /// The next account or project view opens with Manage up (the sidebar's "Manage…").
    var manageOnOpen = false
    /// The account the new-task sheet was opened for (its menu's "New task in account…").
    var composeAccount: String?
    /// The `?` key card.
    var showKeys = false
    /// Which half the keyboard drives: Tab switches. In the sidebar, j/k move `sidebarPick` and ⏎ opens it.
    var pane: Pane = .main
    var sidebarPick: Screen?
    /// On Prep, the column the keyboard drives; Tab walks sidebar → pick → lineup → round.
    var prepColumn: PrepColumn = .pick
    /// A short confirmation toast (mute).
    var flash: Flash?
    /// The last list key (j/k, gg/G, ⌃d/⌃u, ⏎); the list on screen applies it. A new value per press, so a repeat
    /// of the same key still changes it.
    private(set) var listCommand = ListCommand(action: .open, seq: 0)

    func list(_ action: ListCommand.Action) { listCommand = ListCommand(action: action, seq: listCommand.seq + 1) }
    /// Called with the board ref of every task screen opened; the board store keeps it for the Recent section.
    @ObservationIgnored var onOpen: ((String) -> Void)?
    private var back: [Screen] = []
    private var forward: [Screen] = []

    func go(_ s: Screen) {
        pane = .main
        prepColumn = .pick
        if case .task(let ref) = s { onOpen?(ref) }
        guard s != screen else { return }
        back.append(screen)
        if back.count > Tuning.Feedback.historyLimit { back.removeFirst() }
        forward.removeAll()
        move(to: s)
    }

    /// Trackpad swipe: right goes back, left goes forward.
    func swipe(_ direction: Int) {
        if direction > 0, let s = back.popLast() {
            forward.append(screen); Sound.release(0.4); move(to: s)
        } else if direction < 0, let s = forward.popLast() {
            back.append(screen); Sound.click(); move(to: s)
        }
    }

    /// Back one screen when there is one; false when the history is empty.
    func swipeBack() -> Bool {
        guard !back.isEmpty else { return false }
        swipe(1)
        return true
    }

    private func move(to s: Screen) {
        withAnimation(.spring(response: Tuning.Juice.screenResponse, dampingFraction: Tuning.Juice.screenDamping)) { screen = s }
    }
}

/// When the user last moved the pointer, scrolled, typed or clicked in this app. Reading credit and prep time count
/// only while this is recent. A local monitor: it sees only our own windows' events, never system-wide input.
@MainActor
enum InputActivity {
    private(set) static var last = Date.distantPast
    private static var monitor: Any?
    /// Set while the route canvas owns the scroll wheel.
    static var paused = false

    static func install() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { e in
            MainActor.assumeIsolated {
                last = Date()
                // Mouse-moved events reach the monitor only for windows that ask for them.
                if e.window?.acceptsMouseMovedEvents == false { e.window?.acceptsMouseMovedEvents = true }
            }
            return e
        }
        NSApp.windows.forEach { $0.acceptsMouseMovedEvents = true }
    }
}

/// Two-finger horizontal swipes, read from scroll-wheel phases (works without the system swipe-between-pages
/// setting). Calls back with -1 for a swipe left and +1 for a swipe right.
@MainActor
enum Swipe {
    private static var monitor: Any?
    /// Set while the route canvas owns the scroll wheel.
    static var paused = false

    static func install(_ handler: @escaping @MainActor (Int) -> Void) {
        guard monitor == nil else { return }
        var acc = 0.0
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard e.hasPreciseScrollingDeltas, !paused else { return e }
            switch e.phase {
            case .began: acc = 0
            case .changed:
                if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) * Tuning.Feedback.swipeDominance { acc += e.scrollingDeltaX }
            case .ended:
                if abs(acc) > Tuning.Feedback.swipeDistance, Prefs.bool(Prefs.Key.swipe) {
                    let dir = acc > 0 ? 1 : -1
                    MainActor.assumeIsolated { handler(dir); Haptics.align() }
                }
                acc = 0
            default: break
            }
            return e
        }
    }
}
