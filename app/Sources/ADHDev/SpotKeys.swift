import ADHDevCore
import AppKit

/// ⌃Tab, ⌃⇧Tab and ⌃1–4, read before any view sees them (the editor would take Tab). While the cycle is up every key
/// is the panel's: j k and ⌃n ⌃p move, ↵ or o jump, p or a pin, Esc or q stay. Letting go of ⌃ jumps, unless ␣s opened
/// the panel. Plan has no editor, so no spots.
@MainActor
enum SpotKeys {
    private static var monitor: Any?
    private static let tab: UInt16 = 48, escape: UInt16 = 53, returnKey: UInt16 = 36, down: UInt16 = 125, up: UInt16 = 126

    static func install(_ store: SpotStore, workspace: WorkspaceStore) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            MainActor.assumeIsolated { handle(e, store, workspace) } ? nil : e
        }
    }

    /// True when the event was used up.
    private static func handle(_ e: NSEvent, _ store: SpotStore, _ ws: WorkspaceStore) -> Bool {
        guard store.ticket != nil else { return false }
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if e.type == .flagsChanged {
            if let c = store.cycle, !c.sticky, !flags.contains(.control) { store.commit() }
            return false
        }
        let key = e.charactersIgnoringModifiers ?? ""
        let ctrl = flags.contains(.control)
        if store.cycle != nil {
            switch (e.keyCode, key) {
            case (tab, _) where ctrl: store.advance(back: flags.contains(.shift))
            case (down, _), (_, "j"): store.move(by: 1)
            case (up, _), (_, "k"): store.move(by: -1)
            case (_, "n") where ctrl: store.move(by: 1)
            case (_, "p") where ctrl: store.move(by: -1)
            case (returnKey, _), (_, "o"): store.commit()
            case (escape, _), (_, "q"): store.cancel()
            case (_, "p"), (_, "a"): store.togglePinHere()
            default: break
            }
            return true
        }
        guard ws.mode != .plan, ctrl, flags.isDisjoint(with: [.command, .option]) else { return false }
        if e.keyCode == tab { store.advance(back: flags.contains(.shift)); return true }
        if !flags.contains(.shift), let n = Int(key), (1...Tuning.Spots.pins).contains(n) {
            store.jump(slot: n - 1)
            return true
        }
        return false
    }
}
