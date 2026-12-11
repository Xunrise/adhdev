import AppKit
import ADHDevCore

/// ⌃Tab and ⌃⇧Tab cycle the ticket's spots (the panel shows while ⌃ is held; releasing it jumps), ⌃1 to ⌃4 jump to a pin.
/// With the panel up: j k or ↑ ↓ move, ↵ jumps, p pins or unpins, esc stays. Read before the editor sees the keys.
@MainActor
enum SpotKeys {
    private static var monitor: Any?
    private static let tab: UInt16 = 48, escape: UInt16 = 53, returnKey: UInt16 = 36, down: UInt16 = 125, up: UInt16 = 126

    static func install(_ store: SpotStore) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            MainActor.assumeIsolated { handle(e, store) } ? nil : e
        }
    }

    static func remove() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }

    /// True when the event was used up.
    static func handle(_ e: NSEvent, _ store: SpotStore) -> Bool {
        guard store.ticket != nil else { return false }
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if e.type == .flagsChanged {
            if store.cycle != nil, !flags.contains(.control) { store.commit() }
            return false
        }
        let key = e.charactersIgnoringModifiers ?? ""
        if store.cycle != nil {
            switch (e.keyCode, key) {
            case (tab, _): store.advance(back: flags.contains(.shift))
            case (down, _), (_, "j"): store.move(by: 1)
            case (up, _), (_, "k"): store.move(by: -1)
            case (returnKey, _): store.commit()
            case (escape, _): store.cancel()
            case (_, "p"): store.togglePinHere()
            case (_, "1"), (_, "2"), (_, "3"), (_, "4"): store.jump(slot: Int(key)! - 1)
            default: break
            }
            return true
        }
        guard flags.contains(.control), flags.isDisjoint(with: [.command, .option]) else { return false }
        if e.keyCode == tab { store.advance(back: flags.contains(.shift)); return true }
        if !flags.contains(.shift), let n = Int(key), (1...Tuning.Spots.pins).contains(n) {
            store.jump(slot: n - 1)
            return true
        }
        return false
    }
}
