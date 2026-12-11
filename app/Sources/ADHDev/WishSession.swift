import ADHDevCore
import Foundation
import Observation

/// The editor's side of wishlang writing: `wishlang lsp` for the open file (generated and prototype lines, names still to
/// generate), the daemon's last cycle, the notes pinned or hovered in the margin, and a cycle's progress. It exists for
/// every workbench and stays inactive unless the repo has a `wish.toml` and `wishlang` can be found.
@MainActor @Observable
final class WishSession {
    private(set) var active = false
    private(set) var state = WishState()
    private(set) var cycle: WishCycle?
    /// The running cycle's title or latest report, for the header.
    private(set) var progress: String?
    /// ␣w picks it; the view hides runs of lines behind cards.
    var view: WishView = .all
    private(set) var pinned: Set<Int> = []
    /// The anchor of the note the pointer is on, or just left.
    private(set) var hovered: Int?
    private(set) var path = ""
    private(set) var lines: [String] = [""]

    @ObservationIgnored private var lsp: LSPClient?
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var ticket = ""
    @ObservationIgnored private var reload: () -> Void = {}
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var noteHover = NoteHover()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private let api = API()

    var file: WishFile? { active ? WishFile(state: state, cycle: cycle, path: path, lines: lines) : nil }

    /// Starts the server for a repo with a `wish.toml`. `reload` re-reads unedited buffers after a cycle changed files.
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
        client.onChanged = { [weak self] in self?.refresh() }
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
        cycle = nil
        progress = nil
        pinned = []
        hovered = nil
        noteHover = NoteHover()
    }

    private static func wishlang() -> String? {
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
        guard let lsp, let id = languageID(path) else { return }
        self.path = path
        set(text)
        state = WishState()
        pinned = []
        hovered = nil
        noteHover = NoteHover()
        lsp.didOpen(uri(path), languageID: id, text: text)  // not a save: a save runs a cycle
        refresh(delay: 0)
    }

    func changed(text: String) {
        guard let lsp, languageID(path) != nil, text != self.text else { return }
        set(text)
        lsp.didChange(uri(path), text: text)
        refresh()
    }

    /// Saving runs a cycle in the server; its progress comes back through `progressed`.
    func saved() {
        guard let lsp, languageID(path) != nil else { return }
        lsp.didSave(uri(path))
    }

    private func set(_ text: String) {
        self.text = text
        lines = text.components(separatedBy: "\n")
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

    /// `wish/fileState` and the last cycle, asked again once the edits pause. What comes back for a buffer that has moved on is dropped.
    func refresh(delay: Double = Tuning.Wish.stateDelay) {
        refreshTask?.cancel()
        guard ready, let lsp, languageID(path) != nil else { return }
        let target = uri(path), asked = text, askedPath = path
        struct Args: Encodable { let ticket: String; let path: String; let text: String }
        let args = Args(ticket: ticket, path: path, text: text)
        refreshTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            let reply = await lsp.call("wish/fileState", ["textDocument": ["uri": target]])
            let last = try? await api.tool("wish.last_cycle", args, as: WishCycle.Reply.self)
            guard !Task.isCancelled, askedPath == path, asked == text else { return }
            state = WishState(json: reply)
            cycle = last.flatMap(WishCycle.init)
        }
    }

    // MARK: Notes

    /// Pointer on a line's mark (nil when it left): the block's note shows, and after leaving it lingers.
    func hover(line: Int?) {
        guard let file else { return }
        if let line, file.mark(line) != .yours {
            noteHover.enter(anchor: file.anchor(of: line))
            hovered = noteHover.shown(now: Date(), linger: Tuning.Wish.linger)
        } else {
            noteHover.leave(now: Date())
            Task {
                try? await Task.sleep(for: .seconds(Tuning.Wish.linger + 0.02))
                hovered = noteHover.shown(now: Date(), linger: Tuning.Wish.linger)
            }
        }
    }

    /// A click on a mark pins the block's note, or unpins it.
    func pin(line: Int) {
        guard let file, file.mark(line) != .yours else { return }
        pinned = WishNotes.toggled(pinned, anchor: file.anchor(of: line))
    }

    func dismiss(anchor: Int) {
        pinned.remove(anchor)
        if hovered == anchor { noteHover = NoteHover(); hovered = nil }
    }

    /// The notes to show, in line order.
    var notes: [(shown: WishNotes.Shown, note: WishNote)] {
        guard let file else { return [] }
        return WishNotes.shown(pinned: pinned, hovered: hovered).map { ($0, file.note($0.anchor)) }
    }
}
