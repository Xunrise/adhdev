import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// The language server's features in the editor, over `LSPHub`. Each asks the open file's server only when it said in
/// `initialize` that it can, and does nothing otherwise. Requests that typing or scrolling fire wait for a pause; an answer
/// for a buffer that has moved on is dropped. Nothing here waits on the server on the main thread.
@MainActor @Observable
final class CodeIntel {
    struct Row: Identifiable, Equatable {
        let id: Int
        let tag: String
        let title: String
        let detail: String
        var dim = false
    }

    enum ListKind { case references, actions, symbols }

    /// A list the keys go to: references and symbols over the left margin, code actions at the caret.
    struct List {
        var kind: ListKind
        var title: String
        var rows: [Row] = []
        var index = 0
        /// Symbols: what is typed, and whether it searches the workspace or this file (Tab, or an `@` in front).
        var query = ""
        var workspace = true
        var note: String?
    }

    struct Completion {
        var items: [LSP.CompletionItem]
        var shown: [LSP.CompletionItem] = []
        var index = 0
        /// Where the word being completed starts (UTF-16).
        var anchor: Int
        var incomplete: Bool
    }

    private(set) var list: List? { didSet { syncHints() } }
    private(set) var completion: Completion? { didSet { syncHints() } }
    private(set) var signature: LSP.Signature?
    /// The visible lines' inlay hints, where they sit in the buffer; empty while off or stale.
    private(set) var hints: [LSP.PlacedHint] = []
    private(set) var hintsOn = true
    /// The line whose code actions the gutter's lightbulb offers.
    private(set) var bulbLine: Int?

    @ObservationIgnored weak var model: WorkbenchModel?
    private enum Target { case place(String, Int, Int), action(LSP.CodeAction) }
    @ObservationIgnored private var targets: [Target] = []
    @ObservationIgnored private var fileSymbols: [LSP.Symbol]?
    /// Bumped by every edit: an answer asked for an older buffer is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var probed: (line: Int, generation: Int)?
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private var signatureTask: Task<Void, Never>?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored private var bulbTask: Task<Void, Never>?
    @ObservationIgnored private var symbolTask: Task<Void, Never>?
    typealias T = Tuning.Intel

    // MARK: Plumbing

    /// The open file's server, ready, outside the pseudo view (whose offsets are not the file's).
    private var server: LSPHub.Server? {
        guard let m = model, m.projection == nil, !m.openPath.isEmpty else { return nil }
        return m.hub.ready(for: m.openPath)
    }

    private var keys: EditorKeys? { model?.editor?.keys }

    private func position(_ offset: Int) -> LSP.Position {
        let p = TextLines.position(of: offset, starts: model?.lineStarts ?? [0])
        return LSP.Position(line: p.line, character: p.character)
    }

    private func offset(_ p: LSP.Position) -> Int {
        guard let m = model else { return 0 }
        return TextLines.offset(line: p.line, character: p.character, starts: m.lineStarts, length: m.text.utf16.count)
    }

    private static func json(_ p: LSP.Position) -> [String: Any] { ["line": p.line, "character": p.character] }

    private func at(_ s: LSPHub.Server, _ offset: Int) -> [String: Any] {
        ["textDocument": ["uri": s.uri(model?.openPath ?? "")], "position": Self.json(position(offset))]
    }

    /// One line of the open buffer, without its newline.
    private func lineText(_ line: Int) -> String {
        guard let m = model, line >= 0, line < m.lineStarts.count else { return "" }
        let ns = m.text as NSString
        let end = line + 1 < m.lineStarts.count ? m.lineStarts[line + 1] - 1 : ns.length
        return ns.substring(with: NSRange(location: m.lineStarts[line], length: max(0, end - m.lineStarts[line])))
    }

    private func triggers(_ s: LSPHub.Server, _ provider: String, _ keys: String...) -> [String] {
        let p = s.capabilities[provider] as? [String: Any]
        return keys.flatMap { p?[$0] as? [String] ?? [] }
    }

    /// The hint bar shows the keys of what has them.
    private func syncHints() {
        keys?.popupHints = switch list?.kind {
        case .symbols: [("type", "filter"), ("⌃n ⌃p", "move"), ("Tab", list?.workspace == true ? "this file" : "workspace"), ("↵", "jump"), ("Esc", "close")]
        case .references: [("j k", "move"), ("↵", "jump"), ("Esc", "close")]
        case .actions: [("j k", "move"), ("1–9 ↵", "apply"), ("Esc", "close")]
        case nil: completion == nil ? nil : [("⌃n ⌃p", "pick"), ("↵ Tab", "accept"), ("Esc", "close")]
        }
    }

    // MARK: The model's events

    func fileOpened() {
        list = nil
        completion = nil
        signature = nil
        hints = []
        bulbLine = nil
        probed = nil
        generation += 1
        refreshHints()
    }

    func textChanged() {
        generation += 1
        // Hints sit on offsets the edit moved; they come back once the typing pauses.
        if !hints.isEmpty { hints = [] }
        bulbTask?.cancel()
        refreshHints()
    }

    /// The caret moved: a completion it left closes, and the lightbulb asks about its line once the caret rests there.
    func caretMoved(to offset: Int) {
        // The text view's own string: the selection moves before the model hears of the edit that moved it.
        if let c = completion {
            let now = (model?.editor?.string ?? "") as NSString
            if offset < c.anchor || offset > now.length
                || now.substring(with: NSRange(location: c.anchor, length: offset - c.anchor)).contains("\n") { completion = nil }
        }
        let line = position(offset).line
        if let p = probed, p.line == line, p.generation == generation { return }
        probed = (line, generation)
        bulbTask?.cancel()
        if bulbLine != line { bulbLine = nil }
        guard let s = server, s.supports("codeActionProvider") else { return }
        let gen = generation, text = lineText(line)
        let span = LSP.Span(start: .init(line: line, character: 0), end: .init(line: line, character: text.utf16.count))
        bulbTask = Task {
            try? await Task.sleep(for: .seconds(T.actionsDelay))
            guard !Task.isCancelled else { return }
            let actions = await self.actions(s, span)
            guard !Task.isCancelled, gen == generation, probed?.line == line else { return }
            bulbLine = actions.contains { $0.disabled == nil } ? line : nil
        }
    }

    /// Insert mode ended: its cards close.
    func modeChanged(_ mode: Vim.Mode) {
        guard mode != .insert else { return }
        completionTask?.cancel()
        signatureTask?.cancel()
        completion = nil
        signature = nil
    }

    // MARK: Keys

    /// A key while a list or the completion has the keys, or ⌃n / ⌃Space in insert mode; false lets the editor have it.
    func key(_ e: NSEvent, in tv: CodeTextView) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .control, .option])
        guard !flags.contains(.command), list != nil || completion != nil || tv.keys?.vim.mode == .insert else { return false }
        let ctrl = flags == .control
        let ch = (ctrl ? e.charactersIgnoringModifiers : e.characters) ?? ""
        let down = e.keyCode == 125 || (ctrl && ch == "n"), up = e.keyCode == 126 || (ctrl && ch == "p")
        let enter = e.keyCode == 36 || e.keyCode == 76, esc = e.keyCode == 53 || (ctrl && ch == "[")
        if var l = list {
            let typing = l.kind == .symbols
            if esc || (!typing && ch == "q") { list = nil }
            else if enter { choose(in: tv) }
            else if down || (!typing && ch == "j") { move(by: 1) }
            else if up || (!typing && ch == "k") { move(by: -1) }
            else if l.kind == .actions, let n = Int(ch), n >= 1, n <= l.rows.count { l.index = n - 1; list = l; choose(in: tv) }
            else if typing {
                if e.keyCode == 48 { l.workspace.toggle() }
                else if e.keyCode == 51 { if !l.query.isEmpty { l.query.removeLast() } }
                else if !ctrl, !ch.isEmpty, ch.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 0xF700 }) { l.query += ch }
                else { return true }
                list = l
                querySymbols()
            }
            return true
        }
        if var c = completion {
            if down || up {
                c.index = (c.index + (down ? 1 : -1) + c.shown.count) % c.shown.count
                completion = c
            } else if enter || e.keyCode == 48 { accept(in: tv) }
            else if esc { completion = nil }
            else { return false }
            return true
        }
        if tv.keys?.vim.mode == .insert, ctrl, ch == " " || ch == "n" {
            complete(in: tv, trigger: nil)
            return true
        }
        return false
    }

    /// After the text view took a key in insert mode: the completion filters or closes, and trigger characters ask the
    /// server for a completion or the signature.
    func typed(_ e: NSEvent, in tv: CodeTextView) {
        guard tv.keys?.vim.mode == .insert, let s = server, let ch = e.characters?.last else { return }
        let word = e.keyCode == 51 || String(ch).utf16.allSatisfy(LSP.isWord)
        if completion != nil {
            if word {
                filter(caret: tv.caretOffset)
                if completion?.incomplete == true { complete(in: tv, trigger: nil, delay: T.typingDelay) }
            } else {
                completion = nil
            }
        }
        if completion == nil, s.supports("completionProvider"), triggers(s, "completionProvider", "triggerCharacters").contains(String(ch)) {
            complete(in: tv, trigger: ch, delay: T.typingDelay)
        }
        if s.supports("signatureHelpProvider"),
           signature != nil || triggers(s, "signatureHelpProvider", "triggerCharacters", "retriggerCharacters").contains(String(ch)) {
            askSignature(in: tv, trigger: ch)
        }
    }

    private func move(by step: Int) {
        guard var l = list, !l.rows.isEmpty else { return }
        l.index = min(max(0, l.index + step), l.rows.count - 1)
        list = l
    }

    /// A click on a row of a list over the margin.
    func pick(_ index: Int) {
        guard var l = list, l.rows.indices.contains(index) else { return }
        l.index = index
        list = l
        choose(in: nil)
    }

    private func choose(in tv: CodeTextView?) {
        guard let l = list, l.rows.indices.contains(l.index), targets.indices.contains(l.index) else { list = nil; return }
        list = nil
        switch targets[l.index] {
        case .place(let path, let line, let character): model?.jump(to: path, line: line, character: character)
        case .action(let a):
            guard a.disabled == nil, let s = server else { return }
            Task { await run(a, s) }
        }
    }

    private func open(_ kind: ListKind, _ title: String, rows: [Row], targets: [Target], note: String? = nil) {
        self.targets = targets
        completion = nil
        list = List(kind: kind, title: title, rows: rows, note: note)
    }

    // MARK: Diagnostics

    /// `]d` `[d`: the caret to the next or previous problem of the file, round its end.
    func jumpDiagnostic(forward: Bool, in tv: CodeTextView) {
        guard let m = model, m.projection == nil else { return }
        let from = position(tv.caretOffset)
        guard let to = LSP.nextDiagnostic(from: from, in: m.diagnostics.map { .init(line: $0.line, character: $0.character) }, forward: forward) else { return }
        tv.place(caret: offset(to))
    }

    // MARK: References

    /// `gr`: every use of the symbol under the caret, in a list over the left margin, this file's first.
    func references(in tv: CodeTextView) {
        guard let m = model, let s = server, s.supports("referencesProvider") else { return }
        var params = at(s, tv.caretOffset)
        params["context"] = ["includeDeclaration": true]
        let path = m.openPath, buffer = m.text, root = s.root
        Task {
            let found = LSP.locations(await s.request("textDocument/references", params))
                .compactMap { l in s.path(ofURI: l.uri).map { (path: $0, span: l.span) } }
                .sorted { ($0.path == path ? 0 : 1, $0.path, $0.span.start) < ($1.path == path ? 0 : 1, $1.path, $1.span.start) }
            guard path == m.openPath else { return }
            guard !found.isEmpty else { keys?.say("no references"); return }
            // Other files' lines are read off the main thread.
            let others = Set(found.map(\.path)).subtracting([path])
            let lines = await Task.detached {
                var out: [String: [String]] = [:]
                for p in others { out[p] = (try? String(contentsOf: root.appendingPathComponent(p), encoding: .utf8))?.components(separatedBy: "\n") ?? [] }
                return out
            }.value.merging([path: buffer.components(separatedBy: "\n")]) { a, _ in a }
            let rows = found.enumerated().map { i, f in
                Row(id: i, tag: "\(f.span.start.line + 1)", title: (lines[f.path]?[safe: f.span.start.line] ?? "").trimmingCharacters(in: .whitespaces),
                    detail: f.path)
            }
            let files = Set(found.map(\.path)).count
            open(.references, "References · \(found.count) in \(files) file\(files == 1 ? "" : "s")", rows: rows,
                 targets: found.map { .place($0.path, $0.span.start.line, $0.span.start.character) })
        }
    }

    // MARK: Rename

    /// `␣rn`: the hint bar asks for the new name, prefilled with the one under the caret; the server's edit goes into the
    /// open buffer (unsaved) and into the other files on disk.
    func rename(in tv: CodeTextView) {
        guard let m = model, let s = server, s.supports("renameProvider"), let keys = tv.keys else { return }
        let at = tv.caretOffset, path = m.openPath, p = position(at)
        let word = LSP.word(line: lineText(p.line), column: p.character)
        guard !word.isEmpty else { keys.say("E: no name under the caret"); return }
        keys.ask("rename \(word) → ", prefill: word) { [weak self] name in
            guard let self, name != word, path == model?.openPath else { return }
            var params = self.at(s, at)
            params["newName"] = name
            Task {
                let edit = LSP.workspaceEdit(await s.request("textDocument/rename", params))
                guard !edit.isEmpty else { self.keys?.say("E: the server renamed nothing"); return }
                let done = self.apply(edit, server: s)
                self.keys?.say("renamed \(done.edits) in \(done.files) file\(done.files == 1 ? "" : "s")")
            }
        }
    }

    /// A `WorkspaceEdit`: the open buffer is edited in memory (one undoable change, left unsaved); other files of the repo
    /// are rewritten on disk and the server is told. Files outside the repo are left alone.
    @discardableResult
    func apply(_ edit: [LSP.FileEdit], server s: LSPHub.Server) -> (edits: Int, files: Int) {
        guard let m = model, let root = m.root else { return (0, 0) }
        var edits = 0, files = 0, written: [String] = []
        for f in edit {
            guard let path = s.path(ofURI: f.uri) else { continue }
            if path == m.openPath {
                if let tv = m.editor, m.projection == nil { tv.apply(f.edits) } else { m.edited(LSP.apply(f.edits, to: m.text)) }
            } else {
                let url = root.appendingPathComponent(path)
                guard let old = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let new = LSP.apply(f.edits, to: old)
                guard (try? new.write(to: url, atomically: true, encoding: .utf8)) != nil else { continue }
                m.hub.changed(path, text: new)
                written.append(f.uri)
            }
            edits += f.edits.count
            files += 1
        }
        if !written.isEmpty { s.notify("workspace/didChangeWatchedFiles", ["changes": written.map { ["uri": $0, "type": 2] }]) }
        return (edits, files)
    }

    // MARK: Completion

    /// ⌃n, ⌃Space or a trigger character: the server's completions for the caret, filtered by the word typed so far.
    private func complete(in tv: CodeTextView, trigger: Character?, delay: Double = 0) {
        guard let s = server, s.supports("completionProvider") else { return }
        let caret = tv.caretOffset, p = position(caret)
        let anchor = caret - p.character + LSP.wordStart(line: lineText(p.line), column: p.character)
        var params = at(s, caret)
        params["context"] = trigger.map { ["triggerKind": 2, "triggerCharacter": String($0)] } ?? ["triggerKind": 1]
        let gen = generation
        completionTask?.cancel()
        completionTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let (items, incomplete) = LSP.completions(await s.request("textDocument/completion", params))
            guard !Task.isCancelled, gen == generation, tv.keys?.vim.mode == .insert else { return }
            guard !items.isEmpty else { completion = nil; return }
            completion = Completion(items: items, anchor: anchor, incomplete: incomplete)
            filter(caret: tv.caretOffset)
        }
    }

    private func filter(caret: Int) {
        guard var c = completion, let m = model, caret >= c.anchor, position(caret).line == position(c.anchor).line else { completion = nil; return }
        let prefix = (m.text as NSString).substring(with: NSRange(location: c.anchor, length: caret - c.anchor))
        c.shown = LSP.rank(c.items, prefix: prefix)
        c.index = 0
        completion = c.shown.isEmpty ? nil : c
    }

    /// ↵ or Tab: the item's edit (its range reaching the caret, as the word may have grown since), or its text over the word,
    /// with its extra edits (an import); the caret after it.
    private func accept(in tv: CodeTextView) {
        guard let c = completion, c.shown.indices.contains(c.index), let m = model else { return }
        completion = nil
        let item = c.shown[c.index], caret = tv.caretOffset
        var main = item.edit ?? LSP.TextEdit(span: .init(start: position(c.anchor), end: position(caret)), newText: item.insertText)
        if offset(main.span.end) < caret { main.span.end = position(caret) }
        let all = [main] + item.additionalEdits
        let splices = LSP.splices(all, starts: m.lineStarts, length: m.text.utf16.count)
        tv.apply(all, caret: LSP.map(offset(main.span.start), through: splices) + main.newText.utf16.count)
    }

    // MARK: Signature help

    private func askSignature(in tv: CodeTextView, trigger: Character) {
        guard let s = server else { return }
        var params = at(s, tv.caretOffset)
        params["context"] = ["triggerKind": 2, "triggerCharacter": String(trigger), "isRetrigger": signature != nil]
        let gen = generation
        signatureTask?.cancel()
        signatureTask = Task {
            try? await Task.sleep(for: .seconds(T.typingDelay))
            guard !Task.isCancelled else { return }
            let sig = LSP.signature(await s.request("textDocument/signatureHelp", params))
            guard !Task.isCancelled, gen == generation, tv.keys?.vim.mode == .insert else { return }
            signature = sig
        }
    }

    // MARK: Code actions

    private func actions(_ s: LSPHub.Server, _ span: LSP.Span) async -> [LSP.CodeAction] {
        guard let m = model else { return [] }
        // The problems on those lines, so the server can offer their fixes.
        let diags = m.diagnostics.filter { $0.endLine >= span.start.line && $0.line <= span.end.line }.map { d -> [String: Any] in
            ["range": ["start": ["line": d.line, "character": d.character], "end": ["line": d.endLine, "character": d.endCharacter]],
             "message": d.message, "severity": d.severity]
        }
        let r = await s.request("textDocument/codeAction", ["textDocument": ["uri": s.uri(m.openPath)],
                                                            "range": ["start": Self.json(span.start), "end": Self.json(span.end)],
                                                            "context": ["diagnostics": diags]])
        return LSP.codeActions(r)
    }

    /// `␣.`: the actions for the caret (or the V selection), in a card at the caret.
    func codeActions(in tv: CodeTextView) {
        guard let m = model, let s = server, s.supports("codeActionProvider") else { return }
        let span: LSP.Span
        if let lines = tv.visualLines {
            span = .init(start: .init(line: lines.lowerBound, character: 0), end: .init(line: lines.upperBound, character: lineText(lines.upperBound).utf16.count))
            tv.finishVisual()
        } else {
            let p = position(tv.caretOffset)
            span = .init(start: p, end: p)
        }
        let path = m.openPath
        Task {
            let found = await actions(s, span)
            guard path == m.openPath else { return }
            guard !found.isEmpty else { keys?.say("no code actions here"); return }
            let rows = found.enumerated().map { i, a in
                Row(id: i, tag: i < 9 ? "\(i + 1)" : "", title: a.title, detail: a.disabled ?? a.kind ?? "", dim: a.disabled != nil)
            }
            open(.actions, "Code actions", rows: rows, targets: found.map { .action($0) })
        }
    }

    /// Its edit, then its command when the server runs that command (`executeCommand`); a client-side command is skipped.
    private func run(_ a: LSP.CodeAction, _ s: LSPHub.Server) async {
        if !a.edit.isEmpty { apply(a.edit, server: s) }
        guard let c = a.command else { return }
        let commands = (s.capabilities["executeCommandProvider"] as? [String: Any])?["commands"] as? [String] ?? []
        guard commands.contains(c.command) else { return }
        _ = await s.request("workspace/executeCommand", ["command": c.command, "arguments": c.arguments])
    }

    // MARK: Symbols

    /// ⌘T: the workspace's symbols as you type; Tab or an `@` in front searches this file's instead.
    func symbols() {
        guard let s = server, s.supports("workspaceSymbolProvider") || s.supports("documentSymbolProvider") else { return }
        fileSymbols = nil
        targets = []
        completion = nil
        list = List(kind: .symbols, title: "Symbols", workspace: s.supports("workspaceSymbolProvider"))
        querySymbols()
    }

    private func querySymbols() {
        guard var l = list, l.kind == .symbols, let s = server, let m = model else { return }
        let inFile = !l.workspace || l.query.hasPrefix("@")
        let query = l.query.hasPrefix("@") ? String(l.query.dropFirst()) : l.query
        l.title = inFile ? "Symbols · \((m.openPath as NSString).lastPathComponent)" : "Symbols · workspace"
        list = l
        symbolTask?.cancel()
        let path = m.openPath
        if inFile {
            guard s.supports("documentSymbolProvider") else { show([], note: "this server has no outline"); return }
            if let all = fileSymbols { showFile(all, query: query); return }
            symbolTask = Task {
                let all = LSP.symbols(await s.request("textDocument/documentSymbol", ["textDocument": ["uri": s.uri(path)]]))
                guard !Task.isCancelled, path == m.openPath else { return }
                fileSymbols = all
                showFile(all, query: query)
            }
            return
        }
        guard s.supports("workspaceSymbolProvider") else { show([], note: "this server searches no workspace · Tab for this file"); return }
        guard !query.isEmpty else { show([], note: "type a name · @ or Tab for this file"); return }
        symbolTask = Task {
            try? await Task.sleep(for: .seconds(T.symbolDelay))
            guard !Task.isCancelled else { return }
            let found = LSP.symbols(await s.request("workspace/symbol", ["query": query]))
                .compactMap { sym in sym.uri.flatMap(s.path(ofURI:)).map { (sym, $0) } }
            guard !Task.isCancelled else { return }
            show(Fuzzy.rank(query, found) { [$0.0.name] }, note: found.isEmpty ? "no matches" : nil)
        }
    }

    private func showFile(_ all: [LSP.Symbol], query: String) {
        guard let path = model?.openPath else { return }
        let ranked = Fuzzy.rank(query, all) { [$0.name, $0.container ?? ""] }
        show(ranked.map { ($0, path) }, note: ranked.isEmpty ? "no matches" : nil, indent: query.isEmpty)
    }

    private func show(_ found: [(LSP.Symbol, String)], note: String?, indent: Bool = false) {
        guard var l = list, l.kind == .symbols else { return }
        let shown = found.prefix(T.listRows * 4)
        l.rows = shown.enumerated().map { i, f in
            let (sym, path) = f
            let where_ = sym.uri == nil ? "\(sym.position.line + 1)" : "\(path):\(sym.position.line + 1)"
            return Row(id: i, tag: LSP.symbolTag(sym.kind), title: (indent ? String(repeating: "  ", count: sym.depth) : "") + sym.name,
                       detail: [sym.container, where_].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
        l.index = 0
        l.note = note
        targets = shown.map { .place($0.1, $0.0.position.line, $0.0.position.character) }
        list = l
    }

    // MARK: Inlay hints

    /// `␣i`: inlay hints on or off.
    func toggleHints() {
        hintsOn.toggle()
        keys?.say("inlay hints \(hintsOn ? "on" : "off")")
        if hintsOn { refreshHints(delay: 0) } else { hintTask?.cancel(); hints = [] }
    }

    /// The hints of the lines in view (and half a screen round them), once scrolling or typing pauses. A file up to
    /// `fullHintsMaxLines` is asked for whole, once per text, and scrolling places the lines in view from `lspMemo`;
    /// a longer one asks per viewport.
    func refreshHints(delay: Double = T.hintsDelay) {
        hintTask?.cancel()
        guard hintsOn, let m = model, let s = server, s.supports("inlayHintProvider") else { return }
        let rows = max(40, Int(m.viewport.height / Skin.codeLineH) + 1)
        let top = Int(m.viewport.offset / Skin.codeLineH)
        let first = max(0, top - rows / 2), last = min(m.lineCount - 1, top + rows + rows / 2)
        let length = m.text.utf16.count
        let from = first < m.lineStarts.count ? m.lineStarts[first] : length
        let to = last + 1 < m.lineStarts.count ? m.lineStarts[last + 1] : length
        let whole = m.lineCount <= T.fullHintsMaxLines
        let key = WorkbenchModel.hintsKey + m.openPath, buffer = m.text
        func inView(_ all: [LSP.PlacedHint]) -> [LSP.PlacedHint] { whole ? all.filter { $0.offset >= from && $0.offset <= to } : all }
        if whole, let all: [LSP.PlacedHint] = m.lspMemo.cached(key, buffer) {
            let placed = inView(all)
            if placed != hints { hints = placed }
            return
        }
        let range: [String: Any] = whole ? ["start": Self.json(.init(line: 0, character: 0)), "end": Self.json(position(length))]
            : ["start": Self.json(.init(line: first, character: 0)), "end": Self.json(position(to))]
        let params: [String: Any] = ["textDocument": ["uri": s.uri(m.openPath)], "range": range]
        let gen = generation, path = m.openPath
        hintTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            let r = await s.request("textDocument/inlayHint", params)
            // Kept even when scrolling cancelled the wait: the answer is right for this text.
            let all = LSP.place(LSP.inlayHints(r), starts: m.lineStarts, length: m.text.utf16.count)
            if whole, gen == generation, path == m.openPath, buffer == m.text, !all.isEmpty { m.lspMemo.store(key, buffer, all) }
            guard !Task.isCancelled, gen == generation, path == m.openPath, hintsOn else { return }
            let placed = inView(all)
            if placed != hints { hints = placed }
        }
    }
}

/// The marks of the language server: a dot per line with a problem (red error, amber warning, blue note), ticks for them
/// on the minimap, the caret line's problem as its trailing text, and the lightbulb on a line with code actions.
struct IntelMarks: MarkSource {
    private let worst: [Int: LSPClient.Diagnostic]
    private let bulb: Int?

    init(diagnostics: [LSPClient.Diagnostic], bulb: Int?) {
        var w: [Int: LSPClient.Diagnostic] = [:]
        for d in diagnostics where w[d.line].map({ d.severity < $0.severity }) ?? true { w[d.line] = d }
        worst = w
        self.bulb = bulb
    }

    private static func color(_ severity: Int) -> Color? {
        switch severity {
        case 1: Skin.red
        case 2: Skin.amber
        case 3: Skin.blue
        default: nil
        }
    }

    func gutter(line: Int) -> [GutterMark] {
        if let d = worst[line], let c = Self.color(d.severity) { return [GutterMark(line: line, shape: .badge(d.severity == 3 ? "•" : "●"), color: c)] }
        if line == bulb { return [GutterMark(line: line, shape: .symbol("lightbulb.fill"), color: Skin.amber)] }
        return []
    }

    func ticks() -> [MinimapTick] {
        worst.values.filter { $0.severity <= 2 }.sorted { $0.line < $1.line }.map { MinimapTick(line: $0.line, color: Self.color($0.severity)!) }
    }

    func caretText(line: Int) -> String? {
        guard let d = worst[line] else { return nil }
        let first = d.message.components(separatedBy: "\n").first ?? d.message
        return String(first.prefix(Tuning.Intel.messageLimit))
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
