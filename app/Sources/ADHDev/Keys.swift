import AppKit
import ADHDevCore
import SwiftUI

/// Vim-style normal-mode keys, read before SwiftUI sees them. They stay off while a text field has focus or a sheet
/// is up, so typing is never eaten. List movement is posted to `Navigator.list` for the list on screen to apply.
/// ⌘K and ⌘M live in the app menu instead, so they work everywhere.
@MainActor
enum Keys {
    private static var monitor: Any?
    /// Virtual key codes of the keys read by code rather than character.
    private enum Code {
        static let returnKey: UInt16 = 36, enter: UInt16 = 76, escape: UInt16 = 53, down: UInt16 = 125, up: UInt16 = 126, tab: UInt16 = 48
    }

    /// The `g` of a two-key `g…` command was just pressed.
    private static var pendingG = false

    static func install(nav: Navigator, store: BoardStore, fights: FightStore) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { handle(e, nav: nav, store: store, fights: fights) } ? nil : e
        }
    }

    /// True when the key was used up.
    private static func handle(_ e: NSEvent, nav: Navigator, store: BoardStore, fights: FightStore) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .control])
        let ch = e.charactersIgnoringModifiers ?? ""
        if nav.picking { return picker(e, flags: flags, ch: ch, nav: nav) }
        guard let w = e.window, w.attachedSheet == nil, !nav.composing, !nav.managing, !(w.firstResponder is NSTextView), !w.typingInWeb else {
            pendingG = false
            return false
        }

        if e.keyCode == Code.tab, flags.isEmpty, nav.screen == .prep {
            tab(back: e.modifierFlags.contains(.shift), nav: nav)
            return true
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

        if e.keyCode == Code.escape {
            if nav.showKeys { nav.showKeys = false; return true }
            nav.list(.cancel)
            return false
        }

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
            case "d": nav.go(.day(store.charts?.today ?? store.board?.today ?? ""))
            case "b": openFight(needing: true, fights: fights, nav: nav)
            case "r": nav.go(store.round?.fight.map(Screen.battle) ?? .prep)
            case "s": nav.go(.settings)
            default: return false
            }
            return true
        }

        // Off the Pick column, arrows / ⏎ / space must not reach Prep's own Pick handler.
        if nav.screen == .prep, nav.prepColumn != .pick, e.keyCode == Code.down || e.keyCode == Code.up {
            nav.list(.move(.by(e.keyCode == Code.down ? 1 : -1)))
            return true
        }
        if nav.screen == .prep, prepLocal(nav.prepColumn, ch: ch, isReturn: isReturn(e)) {
            nav.list(.local(isReturn(e) ? "⏎" : ch))
            return true
        }

        if isReturn(e) { nav.list(.open); return false }  // not consumed: Prep and buttons handle ⏎ themselves

        switch ch {
        case "s": timer(store: store, nav: nav)
        case "+", "=": adjust(Tuning.Focus.step, store: store, nav: nav)
        case "-": adjust(-Tuning.Focus.step, store: store, nav: nav)
        case "B":
            guard let m = store.breakOffer else { return false }
            nav.flash = Flash(symbol: "cup.and.saucer.fill", text: "Break \(m) min")
            Task { await store.startBreak(m) }
        case "X":
            guard store.focus?.active != nil else { return false }
            nav.flash = Flash(symbol: "xmark.circle", text: "Abandoned")
            Task { await store.stopFocus(completed: false) }
        case "]": cycleFight(1, fights: fights, nav: nav)
        case "[": cycleFight(-1, fights: fights, nav: nav)
        case "j": nav.list(.move(.by(1)))
        case "k": nav.list(.move(.by(-1)))
        case "G": nav.list(.move(.last))
        case "g": pendingG = true
        case "H": nav.swipe(1)
        case "L": nav.swipe(-1)
        case "o": nav.composing = true
        case "/": nav.list(.search); return false  // Prep focuses its own search from the same press
        case "?": nav.showKeys.toggle()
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

    /// Tab on Prep: through its three columns. ⇧Tab goes the other way.
    private static func tab(back: Bool, nav: Navigator) {
        let all = PrepColumn.allCases, here = all.firstIndex(of: nav.prepColumn) ?? 0
        nav.prepColumn = all[(here + (back ? -1 : 1) + all.count) % all.count]
        Sound.hover(0)
    }

    /// The keys each Prep column keeps for itself (j/k and ⏎ in Pick stay with the list and Prep's own handler).
    private static func prepLocal(_ c: PrepColumn, ch: String, isReturn: Bool) -> Bool {
        switch c {
        case .pick: ["h", "l", "!"].contains(ch)
        case .lineup: isReturn || [" ", "J", "K", "x", "c", "e", "i", "q"].contains(ch)
        case .round: isReturn || [" ", "h", "l", "+", "=", "-"].contains(ch)
        }
    }

    /// `s`: start a focus block, or finish the running one.
    private static func timer(store: BoardStore, nav: Navigator) {
        if store.focus?.active != nil {
            nav.flash = Flash(symbol: "checkmark.circle.fill", text: "Focus done")
            Task { await store.stopFocus(completed: true) }
        } else {
            nav.flash = Flash(symbol: "timer", text: "Focus \(store.focusLength) min")
            Task { await store.startFocus() }
        }
    }

    private static func adjust(_ by: Int, store: BoardStore, nav: Navigator) {
        guard store.focus?.active != nil else { return }
        nav.flash = Flash(symbol: "timer", text: by > 0 ? "+\(by) min" : "−\(-by) min")
        Task { await store.adjustFocus(by: by) }
    }

    /// `]` / `[`: the next or previous fight in the top bar, from the one on screen.
    private static func cycleFight(_ by: Int, fights: FightStore, nav: Navigator) {
        let ids = fights.fights.map(\.id)
        guard !ids.isEmpty else { return }
        var at: Int?
        if case .battle(let id) = nav.screen { at = ids.firstIndex(of: id) }
        let i = at.map { ($0 + by + ids.count) % ids.count } ?? (by > 0 ? 0 : ids.count - 1)
        nav.go(.battle(ids[i]))
    }

    /// `gb`: the fight whose boss needs you, else the first one.
    private static func openFight(needing: Bool, fights: FightStore, nav: Navigator) {
        let needs = fights.fights.first { f in f.keys.contains { fights.boss($0)?.boss.session.state == .needs } }
        if let f = needs ?? fights.fights.first { nav.go(.battle(f.id)) }
    }

}

/// `?`: every key on one card. Also shows the short toast that confirms ⌘M.
struct KeysOverlay: View {
    @Environment(Navigator.self) private var nav

    private static let rows: [(String, String)] = [
        ("j  k", "down, up"), ("gg  G", "first, last"), ("⌃d  ⌃u", "10 rows down, up"), ("⏎", "open"),
        ("H  L   ⌃o  ⌃i", "back, forward"), ("/", "filter the list"),
        ("⌘1  ⌘2  ⌘3", "Plan, Code, Review"), ("⌥Tab", "switch unit"), ("⌘\\  ⌘L", "files, ladder"),
        ("gh gf gn gt gp gy gd gs", "home, focus, now, tickets, prep, history, today, settings"),
        ("o", "new task"), ("⌘K", "jump to anything"), ("⌘M", "mute, unmute"),
        ("s   +  −   B   X", "focus: start/done, ±5 min, break, abandon"),
        ("]  [   gb   gr", "next, previous fight · fight that needs you · round"),
        ("tab on Prep", "pick → lineup → round"),
        ("pick: h l  !", "account chip, late only"),
        ("lineup: J K  x  c  e  i  q", "reorder, remove, Claude/solo, ×1.25, invent, quest giver"),
        ("round: h l  + −  ⏎", "length preset, ±5 min, start"),
        ("?  esc", "this card"),
    ]

    var body: some View {
        ZStack {
            if nav.showKeys {
                VStack(alignment: .leading, spacing: 7) {
                    Text(("Keys").uppercased()).font(Skin.sans(16, .black)).padding(.bottom, 4)
                    ForEach(Self.rows, id: \.0) { k, v in
                        HStack(spacing: 16) {
                            Text(k).font(Skin.mono(12, .semibold)).foregroundColor(Skin.blue).frame(width: 180, alignment: .leading)
                            Text(v).font(Skin.sans(12))
                        }
                    }
                }
                .padding(22)
                .background(RoundedRectangle(cornerRadius: 14).fill(Skin.bg.opacity(0.96))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Skin.ink.opacity(0.15))))
                .onTapGesture { nav.showKeys = false }
                .transition(.scale(scale: 0.97).combined(with: .opacity))
            }
            if let f = nav.flash {
                VStack {
                    Label(f.text, systemImage: f.symbol).font(Skin.sans(13, .heavy)).textCase(.uppercase)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Capsule().fill(Skin.card.opacity(0.9)).overlay(Capsule().stroke(Skin.ink.opacity(0.15))))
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
