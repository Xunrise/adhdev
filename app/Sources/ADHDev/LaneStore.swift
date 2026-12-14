import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// `F`: the focus lanes round the function under the caret. The rules and the cards are `Lanes` in Core; this asks the language
/// server, reads the files, has Claude write each card's note (through the daemon) and holds what the views show. An answer for a
/// centre the lanes have moved on from is dropped (`generation`).
@MainActor @Observable
final class LaneStore {
    enum State: Equatable {
        case closed
        /// Asking the server or Claude; the cards that are known show meanwhile.
        case loading(String)
        case shown
        case empty
        /// The notes failed; the cards stay.
        case failed(String)
    }

    /// Claude's lines for a card: what it does, and a note for the ticket's task when it matters.
    struct Note: Equatable { var what: String; var task: String? }

    private(set) var state = State.closed
    private(set) var symbol: String?
    private(set) var cards: [Lanes.Card] = []
    /// Calls out of the repo (std, crates), by name.
    private(set) var externals: [String] = []
    private(set) var cursor = Lanes.Cursor()
    /// The cards have the keys; `Tab` gives them to the code and back.
    private(set) var focused = true
    private(set) var notes: [String: Note] = [:]
    /// Each card's preview lines, coloured as the editor colours them.
    private(set) var previews: [String: [AttributedString]] = [:]

    @ObservationIgnored weak var model: WorkbenchModel?
    @ObservationIgnored private var centre: (path: String, at: LSP.Position)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var follow: Task<Void, Never>?

    var open: Bool { state != .closed }
    var trail: [String] { cursor.trail.map(\.name) }
    func cards(_ lane: Lanes.Lane) -> [Lanes.Card] { cards.filter { $0.lane == lane } }
    var status: String? {
        switch state {
        case .loading(let s), .failed(let s): s
        case .empty: "nothing calls or is called by \(symbol ?? "it")"
        case .closed, .shown: nil
        }
    }

    private var keys: EditorKeys? { model?.editor?.keys }

    // MARK: Open and close

    func close() {
        generation += 1
        task?.cancel()
        follow?.cancel()
        (state, symbol, cards, externals, cursor, focused, notes, previews, centre) = (.closed, nil, [], [], .init(), true, [:], [:], nil)
        keys?.popupHints = nil
    }

    func toggle(in tv: CodeTextView) {
        if open { close(); return }
        guard let m = model, m.projection == nil, let s = m.hub.ready(for: m.openPath) else { tv.keys?.say("lanes: no language server ready"); return }
        guard s.supports("callHierarchyProvider") else { tv.keys?.say("lanes: \(s.language.server.name) has no call hierarchy"); return }
        let p = TextLines.position(of: tv.caretOffset, starts: m.lineStarts)
        focused = true
        centreOn(s, path: m.openPath, at: LSP.Position(line: p.line, character: p.character))
        syncHints()
    }

    private func syncHints() {
        keys?.popupHints = open && focused ? [("j k", "card"), ("h l", "lane"), ("↵", "go there"), ("⌫", "back"), ("Tab", "to the code"), ("Esc F", "close")] : nil
    }

    /// Starts over on the function at `at`: the cards are cleared and asked for again.
    private func centreOn(_ s: LSPHub.Server, path: String, at: LSP.Position) {
        generation += 1
        task?.cancel()
        (cards, externals, notes, previews, symbol) = ([], [], [:], [:], nil)
        cursor.clearSelection()
        centre = (path, at)
        state = .loading("asking \(s.language.server.name)…")
        let gen = generation
        task = Task { await load(s, path: path, at: at, gen: gen) }
    }

    // MARK: Data

    private func load(_ s: LSPHub.Server, path: String, at: LSP.Position, gen: Int) async {
        guard let m = model else { return }
        let live = { [self] in !Task.isCancelled && gen == generation }
        let root = s.root.absoluteString
        let items = LSP.callItems(await s.request("textDocument/prepareCallHierarchy", ["textDocument": ["uri": s.uri(path)], "position": ["line": at.line, "character": at.character]]))
        guard live() else { return }
        guard let item = items.first else { close(); keys?.say("lanes: no function under the caret"); return }
        symbol = item.name
        async let incomingAnswer = s.request("callHierarchy/incomingCalls", ["item": item.request as Any])
        async let outgoingAnswer = s.request("callHierarchy/outgoingCalls", ["item": item.request as Any])
        async let referencesAnswer = s.request("textDocument/references", ["textDocument": ["uri": s.uri(path)],
            "position": ["line": at.line, "character": at.character], "context": ["includeDeclaration": false]])
        let (incoming, outgoing, references) = await (LSP.incomingCalls(incomingAnswer), LSP.outgoingCalls(outgoingAnswer), LSP.locations(referencesAnswer))
        guard live() else { return }

        var files: [String: [String]] = m.openPath == path ? [path: m.text.components(separatedBy: "\n")] : [:]
        func read(_ paths: Set<String>) async {
            let missing = paths.subtracting(files.keys)
            guard !missing.isEmpty else { return }
            let dir = s.root
            // Other files' lines are read off the main thread.
            files.merge(await Task.detached {
                var out: [String: [String]] = [:]
                for p in missing { out[p] = (try? String(contentsOf: dir.appendingPathComponent(p), encoding: .utf8))?.components(separatedBy: "\n") ?? [] }
                return out
            }.value) { a, _ in a }
        }
        let lines = { (p: String) in files[p] ?? [] }
        await read(Set((incoming + outgoing).compactMap { Lanes.path(ofURI: $0.item.uri, root: root) } + references.compactMap { Lanes.path(ofURI: $0.uri, root: root) }))
        guard live() else { return }
        let built = Lanes.build(incoming: incoming, outgoing: outgoing, references: references, lines: lines, root: root)
        show(built.cards, lines: lines)
        externals = built.externals
        cursor.start(cards)
        state = .loading("following callers to tests…")

        // The tests that reach it through its callers, a few hops up.
        var frontier = built.frontier
        for hop in 1...Tuning.Lanes.hops where !frontier.isEmpty && live() {
            var next: [LSP.CallItem] = []
            for f in frontier.prefix(Tuning.Lanes.callersPerHop) {
                let up = LSP.incomingCalls(await s.request("callHierarchy/incomingCalls", ["item": f.request as Any]))
                guard live() else { return }
                await read(Set(up.compactMap { Lanes.path(ofURI: $0.item.uri, root: root) }))
                let r = Lanes.hop(incoming: up, via: f.name, hop: hop, known: Set(cards(.tests).map(\.name)), lines: lines, root: root)
                show(r.tests, lines: lines)
                next += r.next
            }
            frontier = next
        }
        guard live() else { return }
        guard !cards.isEmpty else { state = .empty; return }
        await summarise(gen: gen)
    }

    /// Adds cards, with their previews coloured by tree-sitter (memoised by path and content in `Syntax`).
    private func show(_ new: [Lanes.Card], lines: (String) -> [String]) {
        var coloured: [String: [AttributedString]] = [:]
        for c in new {
            let all = coloured[c.path] ?? CodeRow.highlight(lines(c.path).joined(separator: "\n"), path: c.path)
            coloured[c.path] = all
            previews[c.id] = c.preview.filter(all.indices.contains).map { all[$0] }
        }
        cards += new
    }

    private struct Args: Encodable {
        struct C: Encodable { let id, relation, code: String }
        let ticket, symbol: String
        let cards: [C]
    }
    private struct Reply: Decodable {
        struct C: Decodable { let id, what: String; let task: String? }
        let cards: [C]
    }

    /// One daemon call for every card, with short ids.
    private func summarise(gen: Int) async {
        guard let m = model, let symbol else { return }
        let sent = cards
        state = .loading("Claude is reading \(sent.count) cards…")
        let args = Args(ticket: m.ticket, symbol: symbol, cards: sent.enumerated().map { i, c in .init(id: "c\(i)", relation: "\(c.lane) · \(c.relation)", code: c.context) })
        do {
            let r = try await m.api.tool("lanes.summarise", args, as: Reply.self)
            guard !Task.isCancelled, gen == generation else { return }
            let by = Dictionary(r.cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for (i, c) in sent.enumerated() {
                guard let a = by["c\(i)"] else { continue }
                let task = a.task?.trimmingCharacters(in: .whitespaces)
                notes[c.id] = Note(what: a.what, task: task?.isEmpty == false ? task : nil)
            }
            state = .shown
        } catch {
            if !Task.isCancelled, gen == generation { state = .failed("no summaries: \(error)") }
        }
    }

    // MARK: Keys

    /// Runs in the editor's `keyDown` before the other keys; true when the lanes took the key.
    func key(_ e: NSEvent) -> Bool {
        guard open else { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if focused, e.keyCode == 51 && mods.isEmpty || mods == .control && e.charactersIgnoringModifiers == "o" { back(); return true }
        guard mods.isEmpty else { return false }
        if e.keyCode == 48, keys?.vim.mode != .insert {
            focused.toggle()
            syncHints()
            return true
        }
        guard focused else { return false }
        let ch = e.characters ?? ""
        if e.keyCode == 53 || ch == "F" || ch == "q" { close(); return true }
        switch ch {
        case "j": cursor.move(.next, in: cards)
        case "k": cursor.move(.previous, in: cards)
        case "l": cursor.move(.lane, in: cards)
        case "h": cursor.move(.laneBack, in: cards)
        default:
            guard e.keyCode == 36 || e.keyCode == 76 else { return true }
            let all = Lanes.Cursor.order(cards)
            if let c = all.first(where: { $0.id == cursor.selected }) ?? all.first { jump(c) }
        }
        return true
    }

    /// Goes to the card and re-centres the lanes on its own symbol; a card with none (a tool in a table) only goes there.
    func jump(_ c: Lanes.Card) {
        guard let m = model else { return }
        let at = c.target ?? c.site
        m.jump(to: c.path, line: at.line, character: at.character)
        guard let t = c.target, let s = m.hub.ready(for: c.path) else { close(); return }
        if let n = symbol, let here = centre { cursor.push(.init(name: n, path: here.path, position: here.at)) }
        centreOn(s, path: c.path, at: t)
    }

    /// `⌫` and `⌃o`: the symbol before, in the code and in the lanes.
    func back() {
        guard let m = model, let last = cursor.pop() else { keys?.say("lanes: nothing to go back to"); return }
        m.jump(to: last.path, line: last.position.line, character: last.position.character)
        guard let s = m.hub.ready(for: last.path) else { close(); return }
        centreOn(s, path: last.path, at: last.position)
    }

    /// The caret moved. With the code focused the lanes follow it into another function once it rests; the trail is left alone.
    func caretMoved() {
        guard open, !focused, let m = model, m.projection == nil, let tv = m.editor else { return }
        follow?.cancel()
        let path = m.openPath, line = TextLines.position(of: tv.caretOffset, starts: m.lineStarts).line
        follow = Task {
            try? await Task.sleep(for: .seconds(Tuning.Lanes.followDelay))
            guard !Task.isCancelled, let s = m.hub.ready(for: path) else { return }
            let tree = await s.request("textDocument/documentSymbol", ["textDocument": ["uri": s.uri(path)]])
            guard !Task.isCancelled, open, !focused, let f = LSP.enclosingFunction(line: line, in: tree), !(centre?.path == path && f.name == symbol) else { return }
            centreOn(s, path: path, at: f.at)
        }
    }
}

@MainActor
extension EditorKeys {
    func bindLanes(_ model: WorkbenchModel) {
        let lanes = model.lanes
        bind("F", "lanes", hint: .init("F", "lanes", order: 97)) { [weak lanes] tv in lanes?.toggle(in: tv) }
    }
}
