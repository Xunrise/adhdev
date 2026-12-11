import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// The workbench of one ticket: its repo's files, the open buffer, the language server, and the runs.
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

    private(set) var ticket = ""
    private(set) var repoName = ""
    /// The ticket's project, for a Shape session started from here.
    private(set) var project: String?
    private(set) var root: URL?
    private(set) var files: [String] = []
    private(set) var openPath = ""
    private(set) var text = "" { didSet { testLines = TestFunctions.find(in: text) } }
    private(set) var saved = ""
    var dirty: Bool { text != saved }
    /// Shown in the header and the error strip: what went wrong loading or saving.
    private(set) var error: String?
    /// 0-based caret offset, reported by the editor.
    private(set) var caret = 0

    private(set) var diagnosticsByPath: [String: [LSPClient.Diagnostic]] = [:]
    private(set) var hover: String?
    private(set) var lspStatus = "no language server"
    private(set) var running: RunKind?
    private(set) var last: (kind: RunKind, result: RunResult)?
    var panel: Panel?
    /// tree-sitter highlights, with the language server's semantic tokens laid over them.
    private(set) var tokens: [Syntax.Highlight] = []
    /// A selection the editor applies, and scrolls to, on its next update (go to definition, a problem, a test).
    var pendingSelection: NSRange?
    /// The unit test of the last run, for ⌘R when the caret isn't in one.
    private(set) var lastTest: String?

    // MARK: Pseudocode view

    /// Code by default: the editor stays as it is and Claude's summaries blur code instead (see `veils`).
    var zoom: Zoom = .code { didSet { if zoom != oldValue { toggled = []; reproject() } } }
    /// Rows the reader opened or closed against the zoom, until the zoom changes.
    private(set) var toggled: Set<String> = []
    private(set) var pseudo: PseudoTree?
    /// Where the pseudocode came from, for the zoom bar.
    private(set) var pseudoSource = ""
    private(set) var projection: Projection?
    /// Blocks of the open file to blur under a summary card, and what the reader did to them. Empty while the buffer
    /// has unsaved edits (Claude's ranges rest on the saved lines) or in a pseudo zoom (display lines are not source lines).
    private(set) var veils: [Veil] = []
    private(set) var veilState = VeilState()
    /// The reader's own pieces of the open file, from the daemon; one without an id is still being summarised.
    private(set) var pieces: [Piece] = []
    @ObservationIgnored private var pseudoTask: Task<Void, Never>?

    @ObservationIgnored private let api = API(timeout: 900)
    @ObservationIgnored private var lsp: LSPClient?
    @ObservationIgnored private var lspReady = false
    @ObservationIgnored private var syntaxTokens: [Syntax.Highlight] = []
    @ObservationIgnored private var semanticTokens: [Syntax.Highlight] = []
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    @ObservationIgnored private var tokenTask: Task<Void, Never>?

    // MARK: Derived

    var lineStarts: [Int] { TextLines.starts(text) }
    var diagnostics: [LSPClient.Diagnostic] { diagnosticsByPath[openPath] ?? [] }
    var problems: [Problem] { diagnosticsByPath.sorted { $0.key < $1.key }.flatMap { p, ds in ds.map { Problem(path: p, diagnostic: $0) } } }
    /// 1-based lines of test functions in the open file, with their names.
    private(set) var testLines: [Int: String] = [:]
    var errorLines: Set<Int> { Set(diagnostics.filter { $0.severity == 1 }.map { $0.line + 1 }) }
    var language: String { Syntax.language(for: openPath) ?? "plain text" }
    var languageState: String { "tree-sitter \(language) · \(lspStatus)" }

    /// The header's language line is the whole story: tree-sitter, then the server.
    var caretLine: Int { TextLines.line(containing: min(caret, text.utf16.count), starts: lineStarts) + 1 }

    // MARK: Loading

    func load(ticket: String) async {
        guard self.ticket != ticket else { return }
        stop()
        self.ticket = ticket
        error = nil
        do {
            let detail = try await api.tool("ticket.get", ["key": ticket], as: TicketDetail.self)
            repoName = detail.repo
            project = detail.project
            guard let path = try await api.repos().first(where: { $0.name == detail.repo })?.path else {
                throw APIError.server(status: 404, message: "repo \(detail.repo) has no path")
            }
            root = URL(fileURLWithPath: path)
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
        lsp?.stop()
        lsp = nil
        lspReady = false
        lspStatus = "no language server"
        hoverTask?.cancel()
        tokenTask?.cancel()
    }

    func uri(_ path: String) -> String { root!.appendingPathComponent(path).absoluteString }

    func open(_ path: String, selecting selection: NSRange? = nil) {
        guard let root else { return }
        if dirty { save() }
        guard let content = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
            error = "\(path) is not a text file"
            return
        }
        error = nil
        openPath = path
        saved = content
        text = content
        caret = selection?.location ?? 0
        pendingSelection = selection
        hover = nil
        semanticTokens = []
        syntaxTokens = Syntax.highlights(text, path: path)
        mergeTokens()
        ensureLSP(for: path)
        if lspReady { didOpen(path) }
        refreshTokens()
        fileOpened()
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
        syntaxTokens = Syntax.highlights(text, path: openPath)
        semanticTokens = []
        mergeTokens()
        if lspReady, LanguageServers.languageID(for: openPath) != nil { lsp?.didChange(uri(openPath), text: text) }
        refreshTokens()
        textEdited()
    }

    func caretMoved(to offset: Int) {
        // In the pseudo view the editor's offsets are display offsets: keep the last source caret and show no hover.
        guard projection == nil else { hoverTask?.cancel(); hover = nil; return }
        caret = offset
        hoverTask?.cancel()
        guard lspReady, LanguageServers.languageID(for: openPath) != nil else { hover = nil; return }
        let (line, character) = TextLines.position(of: min(offset, text.utf16.count), starts: lineStarts)
        let target = uri(openPath)
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let lsp else { return }
            let h = await lsp.hover(target, line: line, character: character)
            if !Task.isCancelled { hover = h.map(Self.plain) }
        }
    }

    /// Hover markdown without its code fences.
    private static func plain(_ markdown: String) -> String {
        markdown.components(separatedBy: "\n").filter { !$0.hasPrefix("```") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The editor's vim layer: its mode, pending keys and notices, shown in the bar under the editor.
    var vim = Vim(leader: [.init("w", "write")])
    /// `:q` and `:wq` ask the screen to close the workbench.
    @ObservationIgnored var onQuit: (() -> Void)?

    /// `:e!`: drops unsaved edits and reads the file again.
    func revert() {
        guard !openPath.isEmpty else { return }
        text = saved
        open(openPath)
    }

    func save() {
        guard dirty, let root else { return }
        do {
            try text.write(to: root.appendingPathComponent(openPath), atomically: true, encoding: .utf8)
            saved = text
            if lspReady, LanguageServers.languageID(for: openPath) != nil { lsp?.didSave(uri(openPath)) }
            fileSaved()
        } catch { self.error = "save failed: \(error.localizedDescription)" }
    }

    // MARK: Definition

    func definition(at offset: Int) async {
        guard let root, lspReady, let lsp, LanguageServers.languageID(for: openPath) != nil else { return }
        let (line, character) = TextLines.position(of: offset, starts: lineStarts)
        guard let loc = await lsp.definition(uri(openPath), line: line, character: character), loc.uri.hasPrefix(root.absoluteString) else { return }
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

    private func ensureLSP(for path: String) {
        guard lsp == nil, LanguageServers.languageID(for: path) != nil, let root, let exe = Self.rustAnalyzer() else {
            if lsp == nil, LanguageServers.languageID(for: path) != nil { lspStatus = "rust-analyzer not found" }
            return
        }
        guard let client = try? LSPClient(executable: exe, root: root) else { lspStatus = "rust-analyzer failed to start"; return }
        lsp = client
        lspStatus = "rust-analyzer starting"
        client.onDiagnostics = { [weak self] uri, list in
            guard let self, let root = self.root, uri.hasPrefix(root.absoluteString) else { return }
            let path = String(uri.dropFirst(root.absoluteString.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if list.isEmpty { self.diagnosticsByPath[path] = nil } else { self.diagnosticsByPath[path] = list }
        }
        client.onProgress = { [weak self] title in if self?.lspReady == true { self?.lspStatus = "rust-analyzer: \(title)" } }
        client.onTokensStale = { [weak self] in self?.refreshTokens() }
        Task {
            await client.initialize(root: root)
            guard lsp === client else { return }
            lspReady = true
            lspStatus = "rust-analyzer ready"
            if LanguageServers.languageID(for: openPath) != nil { didOpen(openPath) }
            refreshTokens()
            caretMoved(to: caret)
        }
    }

    /// Only a file in the server's own language is ever sent to it.
    private func didOpen(_ path: String) {
        guard let id = LanguageServers.languageID(for: path) else { return }
        lsp?.didOpen(uri(path), languageID: id, text: text)
        lsp?.didSave(uri(path))
    }

    private func refreshTokens() {
        tokenTask?.cancel()
        guard LanguageServers.languageID(for: openPath) != nil else { return }
        let target = uri(openPath)
        tokenTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, lspReady, let lsp else { return }
            let data = await lsp.semanticTokens(target)
            guard !Task.isCancelled, target == uri(openPath) else { return }
            semanticTokens = SemanticTokens.decode(data, legend: lsp.tokenLegend, text: text)
            mergeTokens()
        }
    }

    private func mergeTokens() {
        // At the same start the semantic token sorts last, so it is painted last and wins.
        tokens = (syntaxTokens.map { ($0, 0) } + semanticTokens.map { ($0, 1) })
            .sorted { ($0.0.range.location, $0.1) < ($1.0.range.location, $1.1) }.map(\.0)
    }

    /// The server's binary: a toolchain's own, then the PATH-style places. (`~/.cargo/bin/rust-analyzer` is a rustup
    /// proxy that fails when the active toolchain lacks the component.)
    private static func rustAnalyzer() -> String? {
        let home = NSHomeDirectory()
        let toolchains = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.rustup/toolchains")) ?? []
        let candidates = toolchains.sorted().map { "\(home)/.rustup/toolchains/\($0)/bin/rust-analyzer" }
            + ["/opt/homebrew/bin/rust-analyzer", "/usr/local/bin/rust-analyzer", home + "/.cargo/bin/rust-analyzer"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Seams for the pseudo view

    private func fileOpened() { toggled = []; veilState.reset(); pieces = []; requestPseudo(); loadPieces() }
    private func fileSaved() { requestPseudo() }
    private func textEdited() {
        // An edit moves the line numbers Claude's ranges rest on, so they go; saving asks again.
        if pseudo != nil { pseudo = nil; pseudoSource = "indentation · edited, save to re-summarise" }
        refreshVeils()
        veilState.reset()
    }

    /// Recomputes the veils from the pieces and the pseudocode on hand, over the open lines. Pieces are found by the
    /// text of their first line, so they follow edits; Claude's ranges rest on the saved lines and wait for a save.
    private func refreshVeils() {
        let lines = lines
        veils = Veils.compute(tree: pseudo, lines: lines, firm: Pieces.veils(pieces, lines: lines))
    }

    /// za, zR, zM (the vim layer calls this) and the gutter eye. The line is the caret's.
    func perform(_ command: VeilCommand) {
        let line = caretLine - 1
        switch command {
        case .toggleAtCaret: if let v = veils.at(line: line) { veilState.toggle(v, caretLine: line) }
        case .showAll: veilState.showAll()
        case .hideAll: veilState.reset()
        case .blurAsOne(let lines): addPiece(lines)
        case .removePiece: removePiece(at: line)
        }
    }

    // MARK: Pieces

    private struct PieceList: Decodable { let pieces: [Piece] }
    private struct PieceAdd: Encodable { let ticket, path: String; let start, end: Int; let text: String }

    private func loadPieces() {
        let path = openPath
        Task {
            guard let r = try? await api.tool("piece.list", ["ticket": ticket, "path": path], as: PieceList.self), path == openPath else { return }
            pieces = r.pieces
            refreshVeils()
        }
    }

    /// zf, the pill, right-click: the lines become one blurred piece, replacing any it covers. It shows at once under
    /// "summarising…" and takes Claude's line when the daemon answers.
    func addPiece(_ range: ClosedRange<Int>) {
        let all = lines
        guard !openPath.isEmpty, range.upperBound < all.count else { return }
        for old in Pieces.overlapping(pieces, lines: all, range: range) { remove(old) }
        let new = Pieces.new(range, lines: all)
        pieces.append(new)
        refreshVeils()
        if let v = veils.first(where: { $0.kind == .piece && $0.sig == range.lowerBound }) { veilState.blur(v) }
        let (path, text) = (openPath, all[range].joined(separator: "\n"))
        Task {
            let r: Piece?
            do {
                r = try await api.tool("piece.add", PieceAdd(ticket: ticket, path: path, start: range.lowerBound, end: range.upperBound, text: text), as: Piece.self)
            } catch {
                self.error = "piece: \(error.localizedDescription)"
                r = nil
            }
            guard path == openPath else { return }
            let mine = pieces.firstIndex { $0.id == nil && $0.start == new.start && $0.first == new.first }
            switch (r, mine) {
            case (let r?, let i?): pieces[i] = Piece(id: r.id, start: new.start, end: new.end, first: new.first, summary: r.summary)
            case (let r?, nil): _ = try? await api.tool("piece.delete", ["id": r.id ?? 0], as: [String: Int].self)  // removed meanwhile
            case (nil, let i?): pieces.remove(at: i)
            case (nil, nil): break
            }
            refreshVeils()
        }
    }

    /// zd, right-click: the piece over this 0-based line goes.
    func removePiece(at line: Int) {
        let all = lines
        let covering = pieces.filter { $0.placed(in: all)?.contains(line) ?? false }
        guard !covering.isEmpty else { return }
        covering.forEach(remove)
        refreshVeils()
    }

    private func remove(_ p: Piece) {
        pieces.removeAll { $0 == p }
        if let id = p.id { Task { _ = try? await api.tool("piece.delete", ["id": id], as: [String: Int].self) } }
    }

    /// The eye in the gutter: toggles the veil whose signature is on that 0-based line.
    func toggleVeil(sigLine: Int) {
        if let v = veils.first(where: { $0.sig == sigLine }) { veilState.toggle(v, caretLine: caretLine - 1) }
    }

    var lines: [String] { text.components(separatedBy: "\n") }

    private func reproject() {
        guard zoom != .code else { projection = nil; return }
        let tree = pseudo ?? PseudoRanges.indentation(lines, summary: (openPath as NSString).lastPathComponent)
        projection = Projection.build(lines: lines, tree: tree, zoom: zoom, toggled: toggled)
    }

    func toggle(_ id: String) {
        if toggled.contains(id) { toggled.remove(id) } else { toggled.insert(id) }
        reproject()
    }

    /// `summarised by Claude`'s answer, or indentation blocks standing in while it is awaited or when it can't be used.
    /// The daemon reads the saved file, so a buffer edited meanwhile makes the answer stale and it is dropped.
    private func requestPseudo() {
        pseudoTask?.cancel()
        pseudo = nil
        refreshVeils()
        pseudoSource = "indentation · waiting for Claude"
        reproject()
        let path = openPath
        struct Summary: Decodable { let summary: String; let nodes: [PseudoNode]; let secs: Double?; let cached: Bool? }
        pseudoTask = Task {
            do {
                let r = try await api.tool("pseudo.summarise", ["path": path, "ticket": ticket], as: Summary.self)
                guard !Task.isCancelled, path == openPath, !dirty else { return }
                let snapped = Syntax.snap(r.nodes, text: text, path: path)
                let nodes = PseudoRanges.validate(snapped ?? r.nodes, within: 1, lines.count)
                guard !nodes.isEmpty else { pseudoSource = "indentation · Claude's ranges didn't fit"; reproject(); return }
                pseudo = PseudoTree(summary: r.summary, nodes: nodes)
                refreshVeils()
                pseudoSource = "summarised by Claude · " + (r.cached == true ? "cached" : String(format: "%.1fs", r.secs ?? 0))
                    + (snapped != nil ? " · snapped to syntax" : "")
            } catch {
                guard !Task.isCancelled, path == openPath else { return }
                pseudoSource = "indentation · fallback, Claude failed: \(String(error.localizedDescription.prefix(80)))"
            }
            reproject()
        }
    }

    /// What a gutter row shows: the source line it stands for (a summary row shows where its range starts), and its marks.
    func gutter(displayLine n: Int) -> (number: Int, summary: Bool, test: String?, error: Bool)? {
        guard let projection else { return (n, false, testLines[n], errorLines.contains(n)) }
        guard n - 1 < projection.rows.count else { return nil }
        let row = projection.rows[n - 1]
        let source = row.line + 1
        let summary: Bool = if case .code = row.kind { false } else { true }
        // A summary that starts on `#[test]` stands for the test on the next line.
        return (source, summary, testLines[source] ?? (summary ? testLines[source + 1] : nil), errorLines.contains(source))
    }

    /// ⌘-click and the like: a display offset as a source offset, nil where no source text is under it.
    func sourceOffset(forDisplay offset: Int) -> Int? {
        guard let projection else { return offset }
        return projection.sourceOffset(forDisplay: offset, lineStarts: lineStarts)
    }

    /// Double-click on a code row: edit it at Code zoom, at the same spot.
    func showCode(at sourceOffset: Int) {
        zoom = .code
        pendingSelection = NSRange(location: sourceOffset, length: 0)
    }

    // MARK: Debug

    #if DEBUG
    /// `ADHDEV_WB_CARET=<line>[:<col>]` (1-based) puts the caret there; `ADHDEV_WB_RUN=<unit|check|test|lint>` runs once; `ADHDEV_WB_ZOOM=<1-4>` sets the zoom (⌘1 to ⌘4); `ADHDEV_WB_TOGGLE=<rows>` and `ADHDEV_WB_EDIT=<row>` click and double-click pseudo rows; `ADHDEV_WB_DEFINE=1` goes to the definition at the caret; `ADHDEV_WB_VEIL=<za|zR|zM|zd>` runs that veil command once the summary is in; `ADHDEV_WB_PIECE=<from>-<to>` (1-based lines) blurs them as one piece.
    private func applyDebug(_ env: [String: String]) {
        if let z = env["ADHDEV_WB_ZOOM"].flatMap(Int.init).flatMap({ Zoom(rawValue: $0 - 1) }) { zoom = z }
        if let c = env["ADHDEV_WB_CARET"] {
            let p = c.split(separator: ":").compactMap { Int($0) }
            if let line = p.first { goingTo(line: line - 1, character: (p.count > 1 ? p[1] : 1) - 1) }
        }
        if env["ADHDEV_WB_DEFINE"] == "1" {
            Task { try? await Task.sleep(for: .seconds(6)); await definition(at: caret) }
        }
        if let z = env["ADHDEV_WB_ZOOM"].flatMap(Int.init).flatMap({ Zoom(rawValue: $0 - 1) }) { zoom = z; if z != .code { pendingSelection = nil } }
        // Once the summary (or its fallback) is in: `TOGGLE` clicks those display rows (1-based, comma-separated),
        // `EDIT` double-clicks that display row.
        let toggles = env["ADHDEV_WB_TOGGLE"]?.split(separator: ",").compactMap { Int($0) } ?? []
        let edit = env["ADHDEV_WB_EDIT"].flatMap(Int.init)
        if !toggles.isEmpty || edit != nil {
            Task {
                for _ in 0..<120 where pseudoSource.hasPrefix("indentation · waiting") { try? await Task.sleep(for: .milliseconds(500)) }
                for n in toggles { if let id = projection?.rows[safe: n - 1]?.id { toggle(id) } }
                if let edit, let row = projection?.rows[safe: edit - 1], let at = sourceOffset(forDisplay: row.range.location + 4) { showCode(at: at) }
            }
        }
        // `za`, `zR` or `zM` once the summary is in.
        if let c = env["ADHDEV_WB_VEIL"].flatMap({ ["za": VeilCommand.toggleAtCaret, "zR": .showAll, "zM": .hideAll, "zd": .removePiece][$0] }) {
            Task {
                for _ in 0..<120 where veils.isEmpty || (c == .removePiece && pieces.isEmpty) { try? await Task.sleep(for: .milliseconds(500)) }
                perform(c)
            }
        }
        // `<from>-<to>` (1-based lines) blurs those lines as one piece.
        if let r = env["ADHDEV_WB_PIECE"]?.split(separator: "-").compactMap({ Int($0) }), r.count == 2, r[0] <= r[1] {
            Task {
                try? await Task.sleep(for: .seconds(2))
                addPiece((r[0] - 1)...(r[1] - 1))
            }
        }
        if let r = env["ADHDEV_WB_REPLACE"], let at = r.range(of: "=>") {
            edited(text.replacingOccurrences(of: String(r[..<at.lowerBound]), with: String(r[at.upperBound...])))
        }
        if let r = env["ADHDEV_WB_RUN"].flatMap(RunKind.init(rawValue:)) {
            Task { try? await Task.sleep(for: .seconds(2)); await run(r) }
        }
    }
    #endif
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
