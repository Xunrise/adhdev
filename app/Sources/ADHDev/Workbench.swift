import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// The workbench of one ticket: its repo's files, the open buffer, the language server, and the runs.
/// What the daemon's per-buffer tools take: the buffer as the editor has it, unsaved edits included.
private struct BufferArgs: Encodable {
    let ticket: String
    let path: String
    let text: String
}

@MainActor @Observable
final class WorkbenchModel {
    enum RunKind: String { case unit, check, test, lint
        var label: String { switch self { case .unit: "Unit test"; case .check: "Check"; case .test: "Tests"; case .lint: "Lint" } }
    }
    enum Panel { case output, problems }

    struct RunResult: Decodable, Sendable {
        let kind: String
        let ok: Bool
        let code: Int?
        let secs: Double
        let output: String
        let firstError: String?
    }

    struct Problem: Identifiable {
        let path: String
        let diagnostic: LSPClient.Diagnostic
        var id: String { "\(path):\(diagnostic.line):\(diagnostic.character):\(diagnostic.message)" }
        var text: String { "\(path):\(diagnostic.line + 1):\(diagnostic.character + 1) \(diagnostic.message)" }
    }

    /// The unit on screen (a ticket key or `NoTask.unit`) and the key the daemon's tools take for it: the same for a
    /// ticket, `repo:<name>` for No task.
    private(set) var unit = ""
    private(set) var ticket = ""
    /// No task, and no project has a repo to explore.
    private(set) var noRepo = false
    private(set) var repoName = ""
    @ObservationIgnored private var loadedChoice: String?
    private(set) var title: String?
    /// The ticket's body: Plan shows it as the goal.
    private(set) var brief: String?
    /// The ticket's project, for a Shape session started from here.
    private(set) var project: String?
    private(set) var root: URL?
    private(set) var files: [String] = []
    private(set) var openPath = ""
    private(set) var text = "" { didSet { lineStarts = TextLines.starts(text); testLines = TestFunctions.find(in: text); rebuildWish() } }
    /// The UTF-16 offset each line of `text` starts at, kept with it: the caret line, the gutter and every jump read it.
    private(set) var lineStarts = [0]
    /// Lines in the buffer (an empty last line after a final newline counts), for the minimap.
    var lineCount: Int { lineStarts.count }
    private(set) var saved = ""
    var dirty: Bool { text != saved }
    /// Shown in the header and the error strip: what went wrong loading or saving.
    private(set) var error: String?
    /// 0-based caret offset, reported by the editor.
    private(set) var caret = 0

    private(set) var diagnosticsByPath: [String: [LSPClient.Diagnostic]] = [:]
    private(set) var hover: String?
    private(set) var running: RunKind?
    private(set) var last: (kind: RunKind, result: RunResult)?
    var panel: Panel?
    /// tree-sitter highlights, with the language server's semantic tokens laid over them.
    private(set) var tokens: [Syntax.Highlight] = []
    /// A selection the editor applies, and scrolls to, on its next update (go to definition, a problem, a test).
    var pendingSelection: NSRange?
    /// A restored place: the editor applies the scroll offset after the selection, without the find flash.
    var pendingScrollY: Double?
    /// The editor's vertical offset, reported by its scroll view (not observed: it changes on every scroll).
    @ObservationIgnored var scrollY = 0.0
    /// The unit test of the last run, for ⌘R when the caret isn't in one.
    private(set) var lastTest: String?

    // MARK: Changes and the minimap

    /// The buffer against HEAD, from the daemon; nil until the first answer and for a file outside git.
    private(set) var changes: LineChanges?
    /// Top-level items of the open file, for the minimap.
    private(set) var items: [CodeItem] = []
    /// The editor's scroll position and size, reported by the editor for the minimap.
    private(set) var viewport = EditorViewport()
    /// Where the minimap asks the editor to scroll to (points); the editor clears it.
    var scrollTarget: Double?
    /// What the ticket says about the file's items (★, descriptions); nothing sets it yet but a debug hook.
    var taskItems = TaskItems()
    /// Sources of marks that run before git's: later stories add theirs here.
    var extraMarks: [any MarkSource] = []
    @ObservationIgnored private var linesTask: Task<Void, Never>?

    struct EditorViewport: Equatable {
        var offset = 0.0
        var height = 0.0
    }

    func scrolled(_ v: EditorViewport) {
        guard v != viewport else { return }
        viewport = v
        intel.refreshHints()
    }

    /// A click or drag on the minimap `height` tall: the editor scrolls so the file position under it is centred.
    func scroll(toMinimapY y: Double, height: Double) {
        scrollTarget = Minimap.scrollOffset(clickY: y, lineCount: lineCount, lineHeight: Double(Skin.codeLineH), height: height, viewport: viewport.height)
    }

    /// The language server's first (a problem's message takes the caret line from the blame), then own marks, then who
    /// wrote it (the stripe, left of the bars), then git's.
    var markSources: [any MarkSource] { [IntelMarks(diagnostics: diagnostics, bulb: intel.bulbLine)] + extraMarks + (showWho ? [WhoMarks(provenance: provenance)] : []) + [wish.active ? WishMarks(file: wishFile, loaded: wish.loaded) : ChangeMarks(changes: changes)] }
    /// The editor's vim mode, as the text view reports it after each key.
    var vimMode: Vim.Mode = .normal
    /// The caret line's trailing text: the blame, unless another source has something to say there. Not while inserting or
    /// selecting lines, as in the design.
    var caretText: String? {
        vimMode == .normal ? markSources.lazy.compactMap { $0.caretText(line: self.caretLine - 1) }.first : nil
    }

    // MARK: Who wrote it

    /// ␣h: the stripes. `provenance` is the daemon's answer for the buffer as last sent.
    private(set) var showWho = false
    private(set) var provenance: Provenance?
    @ObservationIgnored private var whoTask: Task<Void, Never>?

    func toggleWho() {
        showWho.toggle()
        if showWho { refreshWho(delay: 0) } else { whoTask?.cancel(); provenance = nil }
    }

    /// Blames the buffer as it is now once the edits pause; an answer for a buffer that has moved on is dropped (the edit asked again).
    private func refreshWho(delay: Double) {
        whoTask?.cancel()
        guard showWho, !openPath.isEmpty else { return }
        let path = openPath, buffer = text, ticket = ticket
        whoTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let got = try? await api.tool("code.provenance", BufferArgs(ticket: ticket, path: path, text: buffer), as: Provenance.self)
            guard !Task.isCancelled, showWho, path == openPath, buffer == text else { return }
            provenance = got
        }
    }
    /// The minimap's card for what comes before the first item: Rust calls it `use …`, other languages say what it is.
    var leadName: String { openPath.hasSuffix(".rs") ? "use …" : "imports" }

    /// Asks the daemon again once the edits pause; an answer for a buffer that has moved on is dropped.
    private func refreshLines(delay: Double = Tuning.Marks.linesDelay) {
        linesTask?.cancel()
        guard !openPath.isEmpty else { return }
        let path = openPath, buffer = text, ticket = ticket
        linesTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            let got = try? await api.tool("code.lines", BufferArgs(ticket: ticket, path: path, text: buffer), as: LineChanges.self)
            guard !Task.isCancelled, path == openPath, buffer == text else { return }
            changes = got
        }
    }

    // MARK: Pseudocode view (see WorkbenchVeils.swift for the runs and PseudoEdit.swift for editing it)

    /// One zoom for the whole editor. A zoom has its own runs, so what the reader turned sharp is dropped with it.
    var zoom: Zoom = .steps { didSet { if zoom != oldValue { veilStates = [:] } } }
    func zoomBy(_ step: Int) {
        if let z = Zoom(rawValue: zoom.rawValue + step) { zoom = z }
    }
    /// Claude's sections, items and steps for the open file, as far as they are in: an item waiting for Claude is a
    /// placeholder that draws nothing. Nil for a file tree-sitter does not cut into items.
    var pseudo: PseudoTree? { didSet { refreshLayout() } }
    /// Where the pseudocode came from and how far it is, for the status line.
    private(set) var pseudoSource = ""
    /// Claude's answer per item text and sections per item list, for every file this session: an unchanged item is laid
    /// out again at once wherever it moved. The daemon caches them across sessions.
    // ponytail: grows for the session; a cap when a long session's memory shows it
    @ObservationIgnored var pseudoMemo: [String: ItemPseudo] = [:]
    @ObservationIgnored private var sectionsMemo: [String: FileSections] = [:]
    /// The open buffer's items and item list, and what is still to ask Claude about them.
    @ObservationIgnored private var pseudoUnits: [PseudoUnit] = []
    @ObservationIgnored private var pseudoListing = ""
    @ObservationIgnored private var pseudoQueue: [PseudoUnit] = []
    @ObservationIgnored private var sectionsWanted = false
    /// Item texts on their way to Claude (never asked twice at once), how many questions are out, and how many failed
    /// for this buffer.
    @ObservationIgnored private var pseudoInFlight: Set<String> = []
    @ObservationIgnored private var pseudoBusy = 0
    @ObservationIgnored private var pseudoFailed = 0
    /// What the editor draws: runs and their pseudocode, laid out again whenever one of their inputs changes.
    var layout = PseudoLayout()
    /// Step texts the reader changed, and notes standing in for an item's outline, by tree id; a rewrite in flight.
    var editedSteps: [String: String] = [:] { didSet { refreshLayout() } }
    var stepStatus: [String: String] = [:] { didSet { refreshLayout() } }
    var pendingRewrite: PendingRewrite?
    @ObservationIgnored var applyingRewrite = false

    // MARK: Blur (see WorkbenchVeils.swift)

    /// The reader's pieces of the open file, as the daemon keeps them.
    var pieces: [Piece] = [] { didSet { refreshLayout() } }
    /// The runs the reader turned sharp, per file: the eye and za.
    var veilStates: [String: VeilState] = [:] { didSet { refreshLayout() } }

    /// wishlang writing (see WishSession.swift and WorkbenchWish.swift); inactive unless the repo has a `wish.toml`.
    let wish = WishSession()
    /// The open buffer through wishlang: its marks, why, notes and hidden runs. Nil while the project is not a wishlang one.
    var wishFile: WishFile?

    init() {
        extraMarks = [VeilEyes(model: self)]
        intel.model = self
        lanes.model = self
        hub.onHintsStale = { [weak self] in
            self?.lspMemo.clear(prefix: Self.hintsKey)
            self?.intel.refreshHints()
        }
        hub.onApplyEdit = { [weak self] server, edit in (self?.intel.apply(LSP.workspaceEdit(edit), server: server).files ?? 0) > 0 }
        wish.onChange = { [weak self] in self?.rebuildWish() }
        hub.onDiagnostics = { [weak self] path, list in
            if list.isEmpty { self?.diagnosticsByPath[path] = nil } else { self?.diagnosticsByPath[path] = list }
            // Diagnostics come once the server has read the file: hints asked for before that came back empty.
            if path == self?.openPath {
                self?.lspMemo.clear(prefix: Self.hintsKey)
                self?.intel.refreshHints()
            }
        }
        hub.onReady = { [weak self] server in
            guard let self, hub.server(for: openPath) === server else { return }
            hub.open(openPath, text: text)
            lspMemo.clear(prefix: "lsp|")
            refreshTokens()
            caretMoved(to: caret)
            intel.refreshHints(delay: 0)
        }
        hub.onTokensStale = { [weak self] in
            self?.lspMemo.clear(prefix: Self.tokensKey)
            self?.refreshTokens()
        }
        hub.onRoutesChanged = { [weak self] in self?.languageChanged() }
    }

    @ObservationIgnored let api = API(timeout: 900)
    /// The language servers of this repo, one per language; see `LSPHub` for the API features build on.
    @ObservationIgnored let hub = LSPHub()
    /// What the language servers offer in the editor.
    let intel = CodeIntel()
    let lanes = LaneStore()
    /// The text view showing the buffer: its keys, and edits that keep its caret and undo.
    @ObservationIgnored weak var editor: CodeTextView?
    @ObservationIgnored private var syntaxTokens: [Syntax.Highlight] = []
    @ObservationIgnored private var semanticTokens: [Syntax.Highlight] = []
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    @ObservationIgnored private var tokenTask: Task<Void, Never>?
    @ObservationIgnored private var syntaxTask: Task<Void, Never>?

    // MARK: Derived

    var diagnostics: [LSPClient.Diagnostic] { diagnosticsByPath[openPath] ?? [] }
    var problems: [Problem] { diagnosticsByPath.sorted { $0.key < $1.key }.flatMap { p, ds in ds.map { Problem(path: p, diagnostic: $0) } } }
    /// 1-based lines of test functions in the open file, with their names.
    private(set) var testLines: [Int: String] = [:]
    var errorLines: Set<Int> { Set(diagnostics.filter { $0.severity == 1 }.map { $0.line + 1 }) }
    /// The open file's language: the user's per-file choice, else by its name.
    var fileLanguage: Language? { hub.language(for: openPath) }
    var language: String { Syntax.language(for: openPath, override: hub.override(for: openPath)) ?? "plain text" }
    var lspStatus: String { hub.status(for: openPath) }
    var languageState: String { "tree-sitter \(language) · \(lspStatus)" }

    /// The header's language line is the whole story: tree-sitter, then the server.
    var caretLine: Int { TextLines.line(containing: min(caret, text.utf16.count), starts: lineStarts) + 1 }

    // MARK: Loading

    /// `recentProjects`: the projects of the tickets worked on lately, newest first; No task explores the first one's repo.
    /// `choice`: the repo the unit was told to work in (a repo name or an absolute folder), over the automatic one.
    func load(ticket unit: String, recentProjects: [String] = [], choice: String? = nil) async {
        guard self.unit != unit || loadedChoice != choice else { return }
        stop()
        self.unit = unit
        self.ticket = unit
        loadedChoice = choice
        noRepo = false
        error = nil
        do {
            let repo: String
            if let choice {
                // A chosen repo: the daemon's tools take `repo:<name or folder>` in the unit's place.
                if unit != NoTask.unit {
                    let detail = try await api.tool("ticket.get", ["key": unit], as: TicketDetail.self)
                    title = detail.title
                    brief = detail.body
                    project = detail.project
                } else {
                    title = "No task"
                }
                repo = choice
                ticket = NoTask.key(repo: choice)
            } else if unit == NoTask.unit {
                let projects = try await api.tool("project.list", as: [ProjectInfo].self)
                guard let name = NoTask.repo(recentProjects: recentProjects, projects: projects) else { noRepo = true; return }
                repo = name
                ticket = NoTask.key(repo: name)
                title = "No task"
            } else {
                let detail = try await api.tool("ticket.get", ["key": unit], as: TicketDetail.self)
                repo = detail.repo
                title = detail.title
                brief = detail.body
                project = detail.project
            }
            repoName = RepoPicker.label(repo)
            guard let path = repo.hasPrefix("/") ? repo : try await api.repos().first(where: { $0.name == repo })?.path else {
                throw APIError.server(status: 404, message: "repo \(repo) has no path")
            }
            root = URL(fileURLWithPath: path)
            hub.attach(root: root)
            wish.start(root: URL(fileURLWithPath: path), ticket: ticket, reload: { [weak self] in self?.cycleEnded() })
            struct Files: Decodable { let files: [String] }
            files = try await api.tool("workbench.files", ["ticket": ticket], as: Files.self).files.sorted()
        } catch {
            self.error = error.localizedDescription
            return
        }
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        let wanted = env["ADHDEV_WB_FILE"]
        #else
        let wanted: String? = nil
        #endif
        if let first = [wanted, "src/main.rs", "src/lib.rs"].compactMap({ $0 }).first(where: files.contains) ?? files.first { open(first) }
        #if DEBUG
        applyDebug(env)
        #endif
    }

    func stop() {
        wish.stop()
        wishFile = nil
        hub.stopAll()
        hoverTask?.cancel()
        tokenTask?.cancel()
        linesTask?.cancel()
        syntaxTask?.cancel()
    }

    /// Back to where a ticket's mode was left: its file, caret and scroll.
    func restore(_ state: WorkState) {
        if state.file != openPath { open(state.file) }
        guard openPath == state.file else { return }
        let at = min(state.cursor, text.utf16.count)
        caret = at
        pendingSelection = NSRange(location: at, length: 0)
        pendingScrollY = state.scroll
    }

    /// Where the editor is, as a spot: the open file, the item around the caret and its (1-based) line.
    var here: Spot? {
        openPath.isEmpty ? nil : Spot(file: openPath, function: Spots.symbol(at: caretLine, in: text, path: openPath), line: caretLine, at: Date())
    }

    /// Called with the place just left when another file opens.
    @ObservationIgnored var onLeave: ((Spot) -> Void)?

    /// Shows `line` (0-based) of `path`, a few lines down from the top, without the find flash: the tree's preview and open.
    func show(_ path: String, line: Int) {
        if path != openPath { open(path) }
        guard openPath == path else { return }
        pendingSelection = NSRange(location: TextLines.offset(line: line, character: 0, starts: lineStarts, length: text.utf16.count), length: 0)
        pendingScrollY = Double(max(0, line - 4)) * Skin.codeLineH
    }

    /// Where the editor is now, to be saved against a ticket and mode.
    var place: WorkState? {
        openPath.isEmpty ? nil : WorkState(file: openPath, scroll: scrollY, cursor: caret, line: caretLine - 1)
    }

    func uri(_ path: String) -> String { root!.appendingPathComponent(path).absoluteString }

    func open(_ path: String, selecting selection: NSRange? = nil) {
        guard let root else { return }
        if dirty { save() }
        if path != openPath, let left = here { onLeave?(left) }
        guard let content = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
            error = "\(path) is not a text file"
            return
        }
        error = nil
        openPath = path
        saved = content
        pieces = []
        text = content
        caret = selection?.location ?? 0
        pendingSelection = selection
        hover = nil
        // Nothing of the last file's colours or items is laid over this one while its own are worked out.
        semanticTokens = []
        syntaxTokens = []
        items = []
        mergeTokens()
        refreshSyntax()
        changes = nil
        provenance = nil
        refreshLines(delay: 0)
        wish.opened(path: path, text: content)
        loadPieces(of: path)
        refreshWho(delay: 0)
        hub.open(path, text: text)
        refreshTokens()
        fileOpened()
        intel.fileOpened()
    }

    /// `:e!`: the buffer goes back to what is on disk, edits and all.
    func revert() {
        guard let root, !openPath.isEmpty, let content = try? String(contentsOf: root.appendingPathComponent(openPath), encoding: .utf8) else { return }
        edited(content)
        saved = content
        fileSaved()
    }

    /// A wishlang cycle ended: its files changed under the editor, so an unedited buffer reads them again, and the tree learns
    /// of files it made.
    func cycleEnded() {
        reloadFromDisk()
        let ticket = ticket
        struct Files: Decodable { let files: [String] }
        Task {
            guard let got = try? await api.tool("workbench.files", ["ticket": ticket], as: Files.self), ticket == self.ticket else { return }
            files = got.files.sorted()
        }
    }

    /// An automatic run changes files behind the editor's back: take the new text when the buffer has no unsaved edits.
    func reloadFromDisk() {
        guard !dirty, let root, !openPath.isEmpty,
              let content = try? String(contentsOf: root.appendingPathComponent(openPath), encoding: .utf8), content != saved else { return }
        edited(content)
        saved = content
        fileSaved()
    }

    // MARK: Editing

    func edited(_ new: String) {
        guard new != text else { return }
        text = new
        // The old colours stay on the text view's characters, which moved with the edit, until the new ones are in.
        semanticTokens = []
        refreshSyntax()
        hub.changed(openPath, text: text)
        refreshTokens()
        refreshLines()
        wish.changed(text: text)
        refreshWho(delay: Tuning.Marks.linesDelay)
        textEdited()
        intel.textChanged()
    }

    func caretMoved(to offset: Int) {
        caret = offset
        intel.caretMoved(to: offset)
        hoverTask?.cancel()
        guard let server = hub.ready(for: openPath) else { hover = nil; return }
        let (line, character) = TextLines.position(of: min(offset, text.utf16.count), starts: lineStarts)
        let target = uri(openPath)
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let h = await server.client.hover(target, line: line, character: character)
            if !Task.isCancelled { hover = h.map(Self.plain) }
        }
    }

    /// Hover markdown without its code fences.
    private static func plain(_ markdown: String) -> String {
        markdown.components(separatedBy: "\n").filter { !$0.hasPrefix("```") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func save() {
        guard dirty, let root else { return }
        do {
            try text.write(to: root.appendingPathComponent(openPath), atomically: true, encoding: .utf8)
            saved = text
            wish.saved()
            hub.saved(openPath)
            refreshWho(delay: 0)
            fileSaved()
        } catch { self.error = "save failed: \(error.localizedDescription)" }
    }

    // MARK: Definition

    func definition(at offset: Int) async {
        guard let root, let server = hub.ready(for: openPath) else { return }
        let (line, character) = TextLines.position(of: offset, starts: lineStarts)
        guard let loc = await server.client.definition(uri(openPath), line: line, character: character), loc.uri.hasPrefix(root.absoluteString) else { return }
        let path = String(loc.uri.dropFirst(root.absoluteString.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        jump(to: path, line: loc.line, character: loc.character)
    }

    func jump(to path: String, line: Int, character: Int) {
        if path != openPath { open(path) }
        zoom = .code
        goingTo(line: line, character: character)
    }

    /// Where a jump lands in the open file. A seam for the pseudo view, which has to switch to Code first.
    private func goingTo(line: Int, character: Int) {
        pendingSelection = NSRange(location: TextLines.offset(line: line, character: character, starts: lineStarts, length: text.utf16.count), length: 0)
    }

    // MARK: Runs

    /// `test` defaults to the test the caret is in (or the last one run).
    func run(_ kind: RunKind, test: String? = nil) async {
        guard running == nil else { return }
        save()
        var name: String?
        if kind == .unit {
            name = test ?? TestFunctions.name(at: caretLine, in: text) ?? lastTest
            guard let name else {
                last = (kind, RunResult(kind: "unit", ok: false, code: nil, secs: 0, output: "Put the caret in a test function, or click its ▶.", firstError: nil))
                panel = .output
                return
            }
            lastTest = name
        }
        running = kind
        defer { running = nil }
        struct Args: Encodable { let ticket: String; let kind: String; let test: String? }
        do {
            last = (kind, try await api.tool("workbench.run", Args(ticket: ticket, kind: kind.rawValue, test: name), as: RunResult.self))
        } catch {
            last = (kind, RunResult(kind: kind.rawValue, ok: false, code: nil, secs: 0, output: error.localizedDescription, firstError: nil))
        }
        panel = .output
    }

    // MARK: Language server and tokens

    /// The file's language changed (the user's choice, Settings, an install): highlight, server and tokens follow.
    private func languageChanged() {
        guard !openPath.isEmpty else { return }
        semanticTokens = []
        lspMemo.clear(prefix: "lsp|")
        refreshSyntax()
        hub.open(openPath, text: text)
        refreshTokens()
        caretMoved(to: caret)
    }

    /// ␣t and the header's label: the open file is `id` (a language id, `Languages.plain`) or, with nil, back to detection.
    func setLanguage(_ id: String?) {
        guard !openPath.isEmpty else { return }
        hub.setLanguage(id, for: openPath)
        languageChanged()
    }

    /// What the language servers answered, by text: a file that has not changed since is not asked again. The servers'
    /// own "stale" events (and a new server) clear it.
    @ObservationIgnored let lspMemo = ContentMemo()
    static let tokensKey = "lsp|tokens|"
    static let hintsKey = "lsp|hints|"

    private func refreshTokens() {
        tokenTask?.cancel()
        guard hub.language(for: openPath) != nil else { return }
        let target = uri(openPath), path = openPath, buffer = text
        if let t: [Syntax.Highlight] = lspMemo.cached(Self.tokensKey + path, buffer) {
            semanticTokens = t
            mergeTokens()
            return
        }
        tokenTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let server = hub.ready(for: openPath), !server.client.tokenLegend.isEmpty else { return }
            let data = await server.client.semanticTokens(target)
            guard !Task.isCancelled, target == uri(openPath), buffer == text else { return }
            semanticTokens = SemanticTokens.decode(data, legend: server.client.tokenLegend, text: buffer)
            // An empty answer is more likely a server still indexing than a file without tokens: ask again next time.
            if !semanticTokens.isEmpty { lspMemo.store(Self.tokensKey + path, buffer, semanticTokens) }
            mergeTokens()
        }
    }

    /// tree-sitter's colours and the minimap's items for the buffer as it is now. A text seen before is answered at once
    /// from `Syntax`'s memo; a new one is parsed off the main thread and fills in when done (an answer for a buffer that
    /// has moved on is dropped).
    private func refreshSyntax() {
        syntaxTask?.cancel()
        let path = openPath, buffer = text, override = hub.override(for: path)
        if let h = Syntax.cachedHighlights(buffer, path: path, override: override), let i = Syntax.cachedItems(buffer, path: path) {
            applySyntax(h, i)
            return
        }
        syntaxTask = Task {
            let (h, i) = await Task.detached(priority: .userInitiated) { (Syntax.highlights(buffer, path: path, override: override), Syntax.items(buffer, path: path)) }.value
            guard !Task.isCancelled, path == openPath, buffer == text else { return }
            applySyntax(h, i)
        }
    }

    private func applySyntax(_ highlights: [Syntax.Highlight], _ items: [CodeItem]) {
        syntaxTokens = highlights
        self.items = items
        mergeTokens()
    }

    private func mergeTokens() {
        // At the same start the semantic token sorts last, so it is painted last and wins.
        tokens = (syntaxTokens.map { ($0, 0) } + semanticTokens.map { ($0, 1) })
            .sorted { ($0.0.range.location, $0.1) < ($1.0.range.location, $1.1) }.map(\.0)
    }

    // MARK: Seams for the pseudo view

    private func fileOpened() { clearRewrite(); veilStates[openPath] = nil; requestPseudo() }
    /// Saving asks Claude about the items an edit changed; the others are in already.
    private func fileSaved() { requestPseudo() }
    private func textEdited() {
        // Questions about items the edit changed are dropped (saving asks again); those about unchanged items stay queued.
        // Unchanged items keep their pseudocode at their new lines. An applied rewrite seeded its item's answer first.
        if !applyingRewrite {
            clearRewrite()
            veilStates[openPath] = nil
        }
        let queued = Set(pseudoQueue.map(\.code))
        let units = PseudoUnits.of(text, path: openPath).units
        pseudoQueue = units.filter { queued.contains($0.code) }
        assemblePseudo()
    }

    var lines: [String] { text.components(separatedBy: "\n") }

    /// The open buffer's tree from what is in, and the status: how many items have their steps, and whether saving would
    /// ask about the rest.
    private func assemblePseudo() {
        let (units, listing) = PseudoUnits.of(text, path: openPath)
        pseudoUnits = units
        pseudoListing = listing
        pseudo = units.isEmpty ? nil : PseudoUnits.tree(units, results: pseudoMemo, sections: sectionsMemo[listing], lineCount: lines.count)
        let open = units.filter { pseudoMemo[$0.code] == nil }
        let failed = pseudoFailed > 0 ? " · \(pseudoFailed) failed" : ""
        let asking = pseudoInFlight.union(pseudoQueue.map(\.code))
        let unasked = open.contains { !asking.contains($0.code) }
        pseudoSource = units.isEmpty ? "" : open.isEmpty ? "Claude · \(units.count) items" + failed
            : "steps \(units.count - open.count)/\(units.count)" + failed + (unasked ? " · :w asks Claude" : "")
    }

    /// Claude's pseudocode for the buffer, one item at a time: the items on screen first, then the file's sections, then the
    /// rest, `Tuning.Pseudo.parallel` at once. Each item is laid over the code as it lands; plain code shows until then.
    /// Another file replaces the queue, so a closed file's questions that have not gone out are dropped.
    private func requestPseudo() {
        pseudoFailed = 0
        let (units, listing) = PseudoUnits.of(text, path: openPath)
        pseudoQueue = units.filter { pseudoMemo[$0.code] == nil && !pseudoInFlight.contains($0.code) }
        sectionsWanted = !units.isEmpty && sectionsMemo[listing] == nil
        assemblePseudo()
        pumpPseudo()
    }

    /// Sends the next questions while fewer than `Tuning.Pseudo.parallel` are out. A question already out is never
    /// cancelled: its answer is cached by the item's text, which outlives any edit.
    private func pumpPseudo() {
        let path = openPath
        while pseudoBusy < Tuning.Pseudo.parallel, let job = nextPseudoJob() {
            pseudoBusy += 1
            if case .item(let u) = job { pseudoInFlight.insert(u.code) }
            Task { [weak self] in
                await self?.ask(job, path: path)
                guard let self else { return }
                self.pseudoBusy -= 1
                self.pumpPseudo()
            }
        }
    }

    private enum PseudoJob { case item(PseudoUnit), sections }

    /// The next question: an item on screen, else the sections, else the item nearest the screen.
    private func nextPseudoJob() -> PseudoJob? {
        let top = Int(viewport.offset / Skin.codeLineH)
        let visible = top...(top + max(1, Int(viewport.height / Skin.codeLineH)))
        let next = PseudoUnits.ordered(pseudoQueue, visible: visible).first
        if sectionsWanted, next.map({ !$0.lines.overlaps(visible) }) ?? true {
            sectionsWanted = false
            return .sections
        }
        guard let next else { return nil }
        pseudoQueue.removeAll { $0 == next }
        return .item(next)
    }

    private func ask(_ job: PseudoJob, path: String) async {
        struct ItemArgs: Encodable { let path, ticket, code: String }
        struct SectionArgs: Encodable { let path, ticket, items: String }
        do {
            switch job {
            case .item(let u):
                let r = try await api.tool("pseudo.summarise", ItemArgs(path: path, ticket: ticket, code: u.code), as: ItemPseudo.self)
                pseudoMemo[u.code] = r
            case .sections:
                let listing = pseudoListing
                sectionsMemo[listing] = try await api.tool("pseudo.sections", SectionArgs(path: path, ticket: ticket, items: listing), as: FileSections.self)
            }
        } catch {
            if case .item = job, path == openPath { pseudoFailed += 1 }
        }
        if case .item(let u) = job { pseudoInFlight.remove(u.code) }
        guard path == openPath else { return }
        assemblePseudo()
    }

    // MARK: Debug

    #if DEBUG
    /// `ADHDEV_WB_CARET=<line>[:<col>]` (1-based) puts the caret there; `ADHDEV_WB_RUN=<unit|check|test|lint>` runs once; `ADHDEV_WB_ZOOM=<1-4>` sets the zoom (File, Sections, Steps, Code); `ADHDEV_PSEUDO_EDIT=<step id>=<text>` rewrites that step once the pseudocode is in, `ADHDEV_PSEUDO_APPLY=1` applies the rewrite when it arrives; `ADHDEV_WB_DEFINE=1` goes to the definition at the caret; `ADHDEV_WB_OPEN=<file[:line]>,…` opens those one second apart (what the spots remember), or `ADHDEV_WB_OPEN_GAP=<seconds>` apart.
    private func applyDebug(_ env: [String: String]) {
        if let c = env["ADHDEV_WB_CARET"] {
            let p = c.split(separator: ":").compactMap { Int($0) }
            if let line = p.first { goingTo(line: line - 1, character: (p.count > 1 ? p[1] : 1) - 1) }
        }
        if env["ADHDEV_WB_DEFINE"] == "1" {
            Task { try? await Task.sleep(for: .seconds(6)); await definition(at: caret) }
        }
        if let z = env["ADHDEV_WB_ZOOM"].flatMap(Int.init).flatMap({ Zoom(rawValue: $0 - 1) }) { zoom = z }
        pseudoDebug(env)
        if let list = env["ADHDEV_WB_OPEN"]?.split(separator: ",") {
            Task {
                for f in list {
                    try? await Task.sleep(for: .seconds(Double(env["ADHDEV_WB_OPEN_GAP"] ?? "1") ?? 1))
                    let p = f.split(separator: ":")
                    jump(to: String(p[0]), line: (p.count > 1 ? Int(p[1]) ?? 1 : 1) - 1, character: 0)
                }
            }
        }
        if let f = env["ADHDEV_WB_MAP_CLICK"].flatMap(Double.init) {
            Task { try? await Task.sleep(for: .seconds(2)); scroll(toMinimapY: f * viewport.height, height: viewport.height) }
        }
        if let f = env["ADHDEV_WB_ITEMS"], let d = try? Data(contentsOf: URL(fileURLWithPath: f)), let t = try? JSONDecoder().decode(TaskItems.self, from: d) { taskItems = t }
        if let r = env["ADHDEV_WB_REPLACE"], let at = r.range(of: "=>") {
            edited(text.replacingOccurrences(of: String(r[..<at.lowerBound]), with: String(r[at.upperBound...])))
        }
        if let r = env["ADHDEV_WB_RUN"].flatMap(RunKind.init(rawValue:)) {
            Task { try? await Task.sleep(for: .seconds(2)); await run(r) }
        }
    }
    #endif
}
