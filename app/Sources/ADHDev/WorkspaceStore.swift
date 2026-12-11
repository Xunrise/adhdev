import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// The workbench shell's state across tickets: each ticket's mode and per-mode editor place (the Core `Workspace`),
/// the open tools, the Shape session per ticket, and the ⌥Tab switcher. The workbench screen is rebuilt on every
/// ticket change, so everything that must survive a switch lives here.
@MainActor @Observable
final class WorkspaceStore {
    private(set) var workspace = Workspace()
    /// The ticket whose workbench is on screen.
    private(set) var active: String?
    private(set) var switcher: Switcher?
    /// The tools that float over the editor's margins.
    var ladderShown = false
    var treeShown = false
    /// Ticket titles seen in a workbench, for the switcher when the board no longer lists the ticket.
    private(set) var titles: [String: String] = [:]
    private var shapes: [String: ShapeModel] = [:]

    func mode(_ ticket: String) -> WorkMode { workspace.mode(of: ticket) }

    func setMode(_ mode: WorkMode, for ticket: String) { workspace.setMode(mode, for: ticket) }

    /// The workbench of `ticket` came on screen.
    func enter(_ ticket: String) {
        active = ticket
        workspace.enter(ticket)
    }

    /// Its screen went away; a newer ticket's `enter` may already have run.
    func leave(_ ticket: String) { if active == ticket { active = nil } }

    func save(_ state: WorkState, ticket: String, mode: WorkMode) { workspace.save(state, ticket: ticket, mode: mode) }

    func remember(title: String, of ticket: String) { titles[ticket] = title }

    func shape(for ticket: String) -> ShapeModel {
        if let s = shapes[ticket] { return s }
        let s = ShapeModel()
        shapes[ticket] = s
        return s
    }

    // MARK: The leader hook

    /// The key after the space leader on a workbench: ␣p, ␣c, ␣r switch the mode, ␣l the ladder, ␣f the files.
    /// True when it was one of those (the vim layer calls this once it has seen the leader).
    @discardableResult
    func leader(_ key: Character) -> Bool {
        guard let ticket = active else { return false }
        if let m = WorkMode.forLeader(key) { setMode(m, for: ticket); return true }
        switch key {
        case "l": ladderShown.toggle()
        case "f": treeShown.toggle()
        default: return false
        }
        return true
    }

    // MARK: ⌥Tab

    /// ⌥Tab: opens the switcher on the previous ticket, or moves along it.
    func switchStep(by step: Int, recent: [String]) {
        if switcher != nil { switcher?.advance(by: step); return }
        switcher = Switcher.open(current: active, mru: workspace.mru, recent: recent)
        if step < 0 { switcher?.advance(by: step) }
    }

    func cancelSwitch() { switcher = nil }

    /// ⌥ let go: the selected ticket, if the switcher was open.
    func commitSwitch() -> String? {
        defer { switcher = nil }
        return switcher?.selected
    }
}

/// The shell's keys, read before any view sees them: ⌥Tab and its release (the editor would take Tab), and on a workbench
/// ⌘1–3 for the modes, ⌘L for the ladder and ⌘\ for the files. Nothing to do with the sidebar's Tab.
@MainActor
enum ShellKeys {
    private static var monitor: Any?

    static func install(workspace: WorkspaceStore, store: BoardStore, nav: Navigator) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            MainActor.assumeIsolated { handle(e, workspace: workspace, store: store, nav: nav) } ? nil : e
        }
    }

    private static func handle(_ e: NSEvent, workspace ws: WorkspaceStore, store: BoardStore, nav: Navigator) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if e.type == .flagsChanged {
            guard ws.switcher != nil, !flags.contains(.option) else { return false }
            if let key = ws.commitSwitch() { nav.go(.workbench(key)) }
            return false
        }
        if ws.switcher != nil {
            switch e.keyCode {
            case 53: ws.cancelSwitch(); return true
            case 123: ws.switchStep(by: -1, recent: []); return true
            case 124: ws.switchStep(by: 1, recent: []); return true
            default: break
            }
        }
        if flags == .command, let ticket = ws.active {
            switch e.charactersIgnoringModifiers ?? "" {
            case "1", "2", "3": ws.setMode(WorkMode.forDigit(Int(e.charactersIgnoringModifiers!)!)!, for: ticket)
            case "l": withAnimation(.easeOut(duration: 0.15)) { ws.ladderShown.toggle() }
            case "\\": withAnimation(.easeOut(duration: 0.15)) { ws.treeShown.toggle() }
            default: return false
            }
            return true
        }
        guard e.keyCode == 48, flags.contains(.option), flags.isDisjoint(with: [.command, .control]) else { return false }
        ws.switchStep(by: flags.contains(.shift) ? -1 : 1, recent: store.recent.compactMap { $0.item.ref.ticketKey })
        return true
    }
}
