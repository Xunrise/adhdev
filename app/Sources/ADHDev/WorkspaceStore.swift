import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// The shell's state across tickets: each ticket's mode and per-mode editor place (the Core `Workspace`), the open
/// tools, the Shape session per ticket, and the ⌥Tab switcher. The workbench is rebuilt on every ticket change, so
/// everything that must survive a switch lives here.
@MainActor @Observable
final class WorkspaceStore {
    private(set) var workspace = Workspace()
    /// The editor's vim layer and the keys features bind in it.
    let keys = EditorKeys()
    /// The ticket whose workbench is on screen; nil is No task.
    private(set) var active: String?
    private(set) var switcher: Switcher?
    /// The ladder floats over the editor's margin; the file tree is each ticket's `TreeModel`.
    var ladderShown = false
    /// Each ticket's repo on disk, for the switcher's previews.
    private(set) var roots: [String: URL] = [:]
    /// Each unit's chosen repo (a repo name or a folder path); a unit without one works in the automatic repo.
    private(set) var repoChoice: [String: String] = [:]
    private(set) var repoPicker: RepoPicker?
    private var shapes: [String: ShapeModel] = [:]
    private var trees: [String: TreeModel] = [:]

    init() {
        // ␣p ␣c ␣r: the leader's own keys, listed as one entry in which-key.
        for m in WorkMode.allCases {
            let key = String(m.leaderKey)
            keys.bind("␣" + key, m.label.lowercased(), whichKey: m == .plan ? .merged(key: "p c r", label: "plan code review") : .hidden) { [weak self] _ in
                self?.pick(m)
            }
        }
        keys.bind("␣o", "repo") { [weak self] _ in self?.openRepoPicker() }
        keys.bind("␣h", "who wrote it") { $0.model?.toggleWho() }
        // ␣f and - take the keys into the file tree; ␣g steps My path, Claude, Team in Review.
        keys.bind("␣f", "files") { [weak self] _ in self?.toggleTree() }
        keys.bind("-", "files", hint: .init("-", "files", order: 85)) { [weak self] _ in self?.toggleTree() }
        keys.bind("␣g", "paths", whichKey: .hidden) { [weak self] _ in
            guard let self, mode == .review else { return }
            activeTree?.cycleGraph()
        }
    }

    func mode(_ ticket: String) -> WorkMode { workspace.mode(of: ticket) }

    /// The mode on screen: a ticket's own, and Plan (the board) with no task.
    var mode: WorkMode { active.map(mode) ?? .plan }

    func setMode(_ mode: WorkMode, for ticket: String) { workspace.setMode(mode, for: ticket) }

    /// Opens a unit's screen: a ticket's workbench, or the board for nil. Set by the app root.
    @ObservationIgnored var navigate: ((String?) -> Void)?

    /// The mode pill, ⌘1–3 and ␣p ␣c ␣r: the unit on screen goes to `mode`. With no ticket that is No task: its Plan is
    /// the board, its Code and Review are the editor on a repo.
    func pick(_ mode: WorkMode) {
        let unit = active ?? NoTask.unit
        if unit == NoTask.unit {
            if mode == .plan { navigate?(nil); return }
            setMode(mode, for: unit)
            if active == nil { navigate?(unit) }
        } else {
            setMode(mode, for: unit)
        }
    }

    /// The workbench of `ticket` came on screen.
    func enter(_ ticket: String) {
        active = ticket
        workspace.enter(ticket)
    }

    /// Its screen went away; a newer ticket's `enter` may already have run.
    func leave(_ ticket: String) { if active == ticket { active = nil } }

    func save(_ state: WorkState, ticket: String, mode: WorkMode) { workspace.save(state, ticket: ticket, mode: mode) }

    func remember(root: URL, of ticket: String) { roots[ticket] = root }

    func shape(for ticket: String) -> ShapeModel {
        if let s = shapes[ticket] { return s }
        let s = ShapeModel()
        shapes[ticket] = s
        return s
    }

    func tree(for ticket: String) -> TreeModel {
        if let t = trees[ticket] { return t }
        let t = TreeModel()
        trees[ticket] = t
        return t
    }

    var activeTree: TreeModel? { active.map(tree(for:)) }

    /// ⌘\: the file tree over the left margin, with the keys.
    func toggleTree() {
        guard let ticket = active else { return }
        tree(for: ticket).toggle(in: mode(ticket))
    }

    // MARK: Repo picker

    /// ␣o and the unit chip: which repo the unit on screen works in.
    func openRepoPicker() {
        guard repoPicker == nil, switcher == nil else { return }
        let unit = active ?? NoTask.unit
        Task {
            let projects = (try? await API().tool("project.list", as: [ProjectInfo].self)) ?? []
            repoPicker = RepoPicker.open(projects: projects, current: repoChoice[unit])
        }
    }

    func moveRepoPicker(by step: Int) { repoPicker?.move(by: step) }
    func cancelRepoPicker() { repoPicker = nil }

    /// ⏎: the selected repo becomes the unit's; "Choose folder…" asks for one.
    func commitRepoPicker() {
        guard let item = repoPicker?.selected else { return }
        repoPicker = nil
        let unit = active ?? NoTask.unit
        switch item {
        case .automatic: repoChoice[unit] = nil
        case .project(_, let repo, _): repoChoice[unit] = repo
        case .folder:
            #if DEBUG
            if let dir = ProcessInfo.processInfo.environment["ADHDEV_PICK_DIR"] { repoChoice[unit] = dir; return }
            #endif
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Work here"
            if panel.runModal() == .OK, let url = panel.url { repoChoice[unit] = url.path }
        }
    }

    // MARK: ⌥Tab

    /// ⌥Tab: opens the switcher on the previous ticket, or moves along it.
    func switchStep(by step: Int, recent: [String]) {
        if switcher != nil { switcher?.advance(by: step); return }
        // No task is always on offer, after the tickets.
        switcher = Switcher.open(current: active, mru: workspace.mru, recent: Array(recent.prefix(Tuning.Shell.switcherLimit - 1)) + [NoTask.unit])
        if step < 0 { switcher?.advance(by: step) }
    }

    func cancelSwitch() { switcher = nil }

    /// ⌥ let go: the selected ticket, if the switcher was open.
    func commitSwitch() -> String? {
        defer { switcher = nil }
        return switcher?.selected
    }
}

/// The shell's keys, read before any view sees them: ⌥Tab and its release (the editor would take Tab), ⌘1–3 for the
/// modes, ⌘L for the ladder and ⌘\ for the files.
@MainActor
enum ShellKeys {
    private static var monitor: Any?

    static func install(workspace: WorkspaceStore, store: BoardStore, nav: Navigator) {
        guard monitor == nil else { return }
        workspace.navigate = { nav.go(.workbench($0)) }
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
        if ws.repoPicker != nil {
            let ctrl = flags == .control, ch = e.charactersIgnoringModifiers ?? ""
            switch (e.keyCode, ch) {
            case (53, _): ws.cancelRepoPicker()
            case (36, _): ws.commitRepoPicker()
            case (125, _), (_, "j") where flags.isEmpty || ctrl, (_, "n") where ctrl: ws.moveRepoPicker(by: 1)
            case (126, _), (_, "k") where flags.isEmpty || ctrl, (_, "p") where ctrl: ws.moveRepoPicker(by: -1)
            case (_, "G"): ws.moveRepoPicker(by: .max / 2)
            case (_, "g"): ws.moveRepoPicker(by: .min / 2)
            default: break
            }
            return true
        }
        if ws.switcher != nil {
            switch e.keyCode {
            case 53: ws.cancelSwitch(); return true
            case 123: ws.switchStep(by: -1, recent: []); return true
            case 124: ws.switchStep(by: 1, recent: []); return true
            default: break
            }
        }
        if flags == .command {
            let ch = e.charactersIgnoringModifiers ?? ""
            if let digit = Int(ch), let m = WorkMode.forDigit(digit) {
                ws.pick(m)
                return true
            }
            guard ws.active != nil else { return false }
            switch ch {
            case "l": withAnimation(.easeOut(duration: 0.15)) { ws.ladderShown.toggle() }
            case "\\": ws.toggleTree()
            default:
                // The editor's own ⌘ keys: a monitor sees them before the window's key equivalents and the menus do.
                guard let tv = e.window?.firstResponder as? CodeTextView, let c = ch.first else { return false }
                return tv.keys?.command(c, in: tv) == true
            }
            return true
        }
        guard e.keyCode == 48, flags.contains(.option), flags.isDisjoint(with: [.command, .control]) else { return false }
        ws.switchStep(by: flags.contains(.shift) ? -1 : 1, recent: store.recent.compactMap { $0.item.ref.ticketKey })
        return true
    }
}
