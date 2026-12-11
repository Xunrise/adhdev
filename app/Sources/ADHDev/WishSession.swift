import ADHDevCore
import Foundation
import Observation

/// The editor's side of wishlang writing: `wishlang lsp` for the open file (which lines Claude generated, which are still a
/// prototype, which names will be generated), the daemon's last cycle, a cycle's progress, the view `␣w` picked, and the
/// notes pinned or hovered in the margin. It exists for every workbench and stays inactive unless the repo has a `wish.toml`
/// and `wishlang` can be found. What the open buffer looks like through it is `WorkbenchModel.wishFile`.
@MainActor @Observable
final class WishSession {
    private(set) var active = false
    private(set) var state = WishState()
    /// `wish/fileState` has answered for the open buffer: until then nothing is known about it, so nothing is said.
    private(set) var loaded = false
    private(set) var cycle: WishCycle?
    /// The running cycle's title or latest report, for the header.
    private(set) var progress: String?
    /// ␣w picks it; the view hides runs of lines behind cards.
    var view: WishView = .all { didSet { if view != oldValue { onChange() } } }
    /// The anchors of the notes pinned in each file.
    private(set) var pins: [String: Set<Int>] = [:]
    /// The anchor of the note the pointer is on, or just left.
    private(set) var hovered: Int?

    /// State, cycle or view changed: the model builds its `WishFile` and veils again.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var lsp: LSPClient?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var ticket = ""
    @ObservationIgnored private var reload: () -> Void = {}
    @ObservationIgnored private var path = ""
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var noteHover = NoteHover()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let api = API()

    /// Starts the server for a repo with a `wish.toml`. `reload` re-reads the buffer after a cycle changed files.
    func start(root: URL, ticket: String, reload: @escaping () -> Void) {
        stop()
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("wish.toml").path),
              let exe = Self.wishlang(),
              let client = try? LSPClient(executable: exe, arguments: ["lsp"], root: root) else { return }
        self.root = root
        self.ticket = ticket
        self.reload = reload
        lsp = client
        active = true
        client.onProgressValue = { [weak self] v in self?.progressed(v) }
        client.onChanged = { [weak self] in self?.refresh(delay: 0) }
        Task {
            await client.initialize(root: root)
            guard lsp === client else { return }
            ready = true
            refresh(delay: 0)
        }
    }

    func stop() {
        refreshTask?.cancel()
        lsp?.stop()
        lsp = nil
        ready = false
        active = false
        state = WishState()
        loaded = false
        cycle = nil
        progress = nil
        pins = [:]
        hovered = nil
        noteHover = NoteHover()
        view = .all
    }

    /// `ADHDEV_WISHLANG` (DEBUG) names the binary; otherwise the usual install places.
    private static func wishlang() -> String? {
        #if DEBUG
        if let p = ProcessInfo.processInfo.environment["ADHDEV_WISHLANG"] { return p }
        #endif
        let home = NSHomeDirectory()
        return [home + "/.local/bin/wishlang", home + "/.cargo/bin/wishlang", "/opt/homebrew/bin/wishlang", "/usr/local/bin/wishlang"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func uri(_ path: String) -> String { root!.appendingPathComponent(path).absoluteString }

    private func languageID(_ path: String) -> String? {
        switch (path as NSString).pathExtension { case "rs": "rust"; case "java": "java"; default: nil }
    }

    // MARK: The editor's events

    func opened(path: String, text: String) {
        self.path = path
        self.text = text
        state = WishState()
        loaded = false
        hovered = nil
        noteHover = NoteHover()
        onChange()
        guard let lsp, let id = languageID(path) else { return }
        lsp.didOpen(uri(path), languageID: id, text: text)  // not a save: a save runs a cycle
        refresh(delay: 0)
    }

    /// An edit: what you type is yours at once, and new names show as "will be generated" once the server has caught up.
    func changed(text: String) {
        guard text != self.text else { return }
        self.text = text
        guard let lsp, languageID(path) != nil else { return }
        lsp.didChange(uri(path), text: text)
        refresh()
    }

    /// Saving runs a cycle in the server; its progress comes back through `progressed`.
    func saved() {
        guard let lsp, languageID(path) != nil else { return }
        lsp.didSave(uri(path))
    }

    // MARK: Server state

    private func progressed(_ v: [String: Any]) {
        switch v["kind"] as? String {
        case "begin": progress = v["title"] as? String ?? "cycle"
        case "report": progress = v["message"] as? String ?? progress
        default:
            progress = nil
            reload()
            refresh(delay: 0)
        }
    }

    /// `wish/fileState` and the last cycle, asked again once the edits pause. What comes back for a buffer that has moved on
    /// is dropped.
    func refresh(delay: Double = Tuning.Wish.stateDelay) {
        refreshTask?.cancel()
        guard ready, let lsp else { return }
        let target = uri(path), asked = text, askedPath = path
        let known = languageID(path) != nil
        struct Args: Encodable { let ticket: String; let path: String; let text: String }
        let args = Args(ticket: ticket, path: path, text: text)
        refreshTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            // The tree's ⚙ needs the cycle's files even where the open file is not one the server reads.
            let reply = known ? await lsp.call("wish/fileState", ["textDocument": ["uri": target]]) : nil
            let last = try? await api.tool("wish.last_cycle", args, as: WishCycle.Reply.self)
            guard !Task.isCancelled, askedPath == path, asked == text else { return }
            state = WishState(json: reply)
            loaded = known
            cycle = last.flatMap(WishCycle.init)
            onChange()
        }
    }

    // MARK: Notes

    /// The pointer is on a note's mark or on the note itself (`anchor`), or it left (nil): a note shows at once, and after
    /// leaving it lingers.
    func pointer(on anchor: Int?) {
        if let anchor {
            noteHover.enter(anchor: anchor)
            settle()
        } else {
            noteHover.leave(now: Date())
            Task {
                try? await Task.sleep(for: .seconds(Tuning.Wish.linger + 0.02))
                settle()
            }
        }
    }

    private func settle() {
        let shown = noteHover.shown(now: Date(), linger: Tuning.Wish.linger)
        if shown != hovered { hovered = shown }
    }

    /// A click on a mark or a note: pins it, or lets a pinned one go.
    func togglePin(anchor: Int) {
        pins[path] = WishNotes.toggled(pins[path] ?? [], anchor: anchor)
        if hovered == anchor, pins[path]?.contains(anchor) != true {
            // Dismissing a note under the pointer must not leave it showing as a hover.
            noteHover = NoteHover()
            hovered = nil
        }
    }

    /// The notes to show for the open file: every pinned one, plus the hovered one.
    var notes: [WishNotes.Shown] { WishNotes.shown(pinned: pins[path] ?? [], hovered: hovered) }
}
