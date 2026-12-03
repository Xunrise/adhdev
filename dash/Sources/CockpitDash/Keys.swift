import AppKit
import DashCore
import SwiftUI

/// Vim-style normal-mode keys, read before SwiftUI sees them. They stay off while a text field has focus or a sheet
/// is up, so typing is never eaten. List movement is posted to `Navigator.list` for the list on screen to apply.
/// ⌘K and ⌘M live in the app menu instead, so they work everywhere.
@MainActor
enum Keys {
    private static var monitor: Any?
    /// Virtual key codes of the keys read by code rather than character.
    private enum Code {
        static let returnKey: UInt16 = 36, enter: UInt16 = 76, escape: UInt16 = 53, down: UInt16 = 125, up: UInt16 = 126
    }

    /// The `g` of a two-key `g…` command was just pressed.
    private static var pendingG = false

    static func install(nav: Navigator, clients: @escaping @MainActor () -> [String], today: @escaping @MainActor () -> String) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { handle(e, nav: nav, clients: clients, today: today) } ? nil : e
        }
    }

    /// True when the key was used up.
    private static func handle(_ e: NSEvent, nav: Navigator, clients: () -> [String], today: () -> String) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .control])
        let ch = e.charactersIgnoringModifiers ?? ""
        if nav.picking { return picker(e, flags: flags, ch: ch, nav: nav) }
        guard let w = e.window, w.attachedSheet == nil, !nav.composing, !(w.firstResponder is NSTextView) else {
            pendingG = false
            return false
        }

        if flags == .control {
            switch ch {
            case "d": nav.list(.move(.by(Tuning.Keys.page)))
            case "u": nav.list(.move(.by(-Tuning.Keys.page)))
            case "o": nav.swipe(1)
            case "i": nav.swipe(-1)
            default: return false
            }
            return true
        }
        guard flags.isEmpty else { return false }

        if isReturn(e) { nav.list(.open); return false }  // not consumed: Prep and buttons handle ⏎ themselves
        if e.keyCode == Code.escape, nav.showKeys { nav.showKeys = false; return true }

        if pendingG {
            pendingG = false
            switch ch {
            case "g": nav.list(.move(.first))
            case "h": nav.go(.home)
            case "f": nav.go(.focus)
            case "n": nav.go(.now)
            case "p": nav.go(.prep)
            case "t": nav.go(.tickets)
            case "y": nav.go(.history)
            case "d": nav.go(.day(today()))
            case "s": nav.go(.settings)
            default: return false
            }
            return true
        }

        switch ch {
        case "j": nav.list(.move(.by(1)))
        case "k": nav.list(.move(.by(-1)))
        case "G": nav.list(.move(.last))
        case "g": pendingG = true
        case "H": nav.swipe(1)
        case "L": nav.swipe(-1)
        case "J", "K": cycle(ch == "J" ? 1 : -1, nav: nav, clients: clients())
        case "o": nav.composing = true
        case "?": nav.showKeys.toggle()
        case "1"..."9":
            let list = sidebar(clients()), i = Int(ch)! - 1
            guard i < list.count else { return false }
            nav.go(list[i])
        default: return false
        }
        return true
    }

    /// While the picker is open its field has focus: arrows and ⌃n/⌃p/⌃j/⌃k move, ⏎ opens, esc closes.
    private static func picker(_ e: NSEvent, flags: NSEvent.ModifierFlags, ch: String, nav: Navigator) -> Bool {
        switch (flags, e.keyCode, ch) {
        case (_, Code.down, _), (.control, _, "n"), (.control, _, "j"): nav.list(.move(.by(1)))
        case (_, Code.up, _), (.control, _, "p"), (.control, _, "k"): nav.list(.move(.by(-1)))
        case (_, Code.escape, _): nav.picking = false
        case _ where isReturn(e): nav.list(.open)
        default: return false
        }
        return true
    }

    private static func isReturn(_ e: NSEvent) -> Bool { e.keyCode == Code.returnKey || e.keyCode == Code.enter }

    /// The sidebar's order: `1`…`9` and `J`/`K` walk it.
    private static func sidebar(_ clients: [String]) -> [Screen] {
        [.home, .focus, .now, .tickets] + clients.map(Screen.client) + [.settings]
    }

    private static func cycle(_ by: Int, nav: Navigator, clients: [String]) {
        let list = sidebar(clients)
        var here = nav.screen
        if case .day = here { here = .home }  // HOME stays lit on its Day and History pages
        if here == .history { here = .home }
        let i = list.firstIndex(of: here) ?? 0
        nav.go(list[(i + by + list.count) % list.count])
    }
}

/// `?`: every key on one card. Also shows the short toast that confirms ⌘M.
struct KeysOverlay: View {
    @Environment(\.skin) private var skin
    @Environment(Navigator.self) private var nav

    private static let rows: [(String, String)] = [
        ("j  k", "down, up"), ("gg  G", "first, last"), ("⌃d  ⌃u", "10 rows down, up"), ("⏎", "open"),
        ("H  L   ⌃o  ⌃i", "back, forward"), ("J  K", "next, previous sidebar entry"), ("1 … 9", "sidebar entry"),
        ("gh gf gn gt gp gy gd gs", "home, focus, now, tickets, prep, history, today, settings"),
        ("o", "new task"), ("⌘K", "jump to anything"), ("⌘M", "mute, unmute"), ("?  esc", "this card"),
    ]

    var body: some View {
        ZStack {
            if nav.showKeys {
                VStack(alignment: .leading, spacing: 7) {
                    Text(skin.cased("Keys")).font(skin.font(.title, 16, .black)).padding(.bottom, 4)
                    ForEach(Self.rows, id: \.0) { k, v in
                        HStack(spacing: 16) {
                            Text(k).font(skin.font(.code, 12, .semibold)).foregroundColor(skin.ink.primary).frame(width: 180, alignment: .leading)
                            Text(v).font(skin.font(.body, 12))
                        }
                    }
                }
                .padding(22)
                .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.bg.opacity(0.96))
                    .overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(skin.ink.ink.opacity(0.15))))
                .onTapGesture { nav.showKeys = false }
                .transition(.scale(scale: 0.97).combined(with: .opacity))
            }
            if let f = nav.flash {
                VStack {
                    Label(f.text, systemImage: f.symbol).font(skin.font(.label, 13, .heavy)).textCase(skin.caps)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Capsule().fill(skin.ink.shade.opacity(0.9)).overlay(Capsule().stroke(skin.ink.ink.opacity(0.15))))
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: f) {
                            try? await Task.sleep(for: .seconds(Tuning.Keys.flashSeconds))
                            if !Task.isCancelled, nav.flash == f { nav.flash = nil }
                        }
                    Spacer()
                }
                .padding(.top, 80)
            }
        }
        .animation(.easeOut(duration: 0.15), value: nav.showKeys)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: nav.flash)
    }
}
