import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// One ticket's file tree: the Core `TreeBrowser` fed with the repo's files, what the branch changed, the symbols of
/// each file and the visit path, plus the keys' focus and the filter prompt. Selecting a file previews it in the
/// workbench's editor; ↵ or a click keeps it, Esc puts the kept file back.
@MainActor @Observable
final class TreeModel {
    enum Change: String { case modified = "M", added = "A" }

    /// The tabs over the path graph in Review; only My path has data.
    static let graphs: [(name: String, empty: String)] = [
        ("My path", "Nothing visited yet."),
        ("Claude", "No Claude run while browsing."),
        ("Team", "Nobody else has walked this ticket yet."),
    ]

    var browser = TreeBrowser() { didSet { relayout() } }
    /// Open over the left margin; Review pins it open whatever this says.
    var isOpen = false
    /// The tree has the keys.
    var focused = false
    /// The `/` filter: files whose path contains it.
    var filter = "" { didSet { relayout() } }
    /// The text typed after `/` while the filter prompt is up.
    var prompt: String?
    /// The key typed first of a two-key command (`z`, `g`).
    var pending = ""
    var graph = 0
    /// ␣g: My path, Claude, Team.
    func cycleGraph() { graph = (graph + 1) % Self.graphs.count }

    private(set) var layout = TreeLayout.empty
    private(set) var changes: [String: Change] = [:] { didSet { relayout() } }
    private var paths = VisitPaths() { didSet { relayout() } }
    /// My path: the steps taken in Review. Visits in Code are kept apart and never drawn.
    var visits: VisitPath { paths[.review] }
    private(set) var rootName = ""

    @ObservationIgnored private(set) weak var wb: WorkbenchModel?
    @ObservationIgnored private var nodes: [FileTree.Node] = []
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var reviewing = false
    @ObservationIgnored private var mode = WorkMode.code
    @ObservationIgnored private var relaying = false
    /// Where the kept file's editor was while another file is previewed.
    @ObservationIgnored private(set) var keptPlace: WorkState?
    @ObservationIgnored private var shown: TreeBrowser.Spot?
    @ObservationIgnored private var diskOutlines: [String: [Syntax.Symbol]] = [:]
    @ObservationIgnored private var purposes: [String: String] = [:]
    @ObservationIgnored private let api = API()
    @ObservationIgnored private var ticket = ""

    /// The file you work in.
    var current: String { browser.kept ?? "" }

    func shown(in mode: WorkMode) -> Bool { mode != .plan && (isOpen || mode == .review) }

    // MARK: Feeding

    /// The workbench loaded `ticket`'s repo.
    func attach(_ wb: WorkbenchModel, ticket: String) {
        self.wb = wb
        self.ticket = ticket
        // Another repo (the unit's choice changed): the old tree and paths mean nothing in it.
        if root != nil, root != wb.root { paths = VisitPaths(); browser = TreeBrowser() }
        root = wb.root
        rootName = wb.root?.lastPathComponent ?? wb.repoName
        nodes = FileTree.build(wb.files)
        diskOutlines = [:]
        relayout()
        Task { await refreshChanges() }
    }

    func refreshChanges() async {
        struct Reply: Decodable { let changes: [String: String] }
        guard !ticket.isEmpty, let r = try? await api.tool("workbench.changes", ["ticket": ticket], as: Reply.self) else { return }
        changes = r.changes.compactMapValues(Change.init(rawValue:))
    }

    /// A file was saved: its symbols and the branch's changes may differ.
    func refresh() {
        diskOutlines = [:]
        relayout()
        Task { await refreshChanges() }
    }

    /// The workbench opened a file on its own (a restore, a jump, the first load).
    func opened(_ path: String) {
        guard browser.preview == nil, !path.isEmpty else { return }
        browser.didOpen(path)
        shown = nil
        keptPlace = nil
    }

    /// The caret is on `line` (0-based) of the open file: one more step of My path, unless a preview is showing.
    func visit(path: String, line: Int, text: String) {
        guard browser.preview == nil, !path.isEmpty else { return }
        paths.record(mode: mode, path: path, line: line, symbols: Syntax.outline(text, path: path))
        if reviewing { seedPath() }
    }

    /// Review: unfolds the folders of every file on the path and shows the symbols of those visited by function.
    func seedPath() {
        browser.expanded.formUnion(visits.visits.flatMap { FileTree.parents(of: $0.path) })
        browser.showSymbols(of: visits.visits.filter { $0.symbolLine != nil }.map(\.path))
    }

    func modeChanged(to mode: WorkMode) {
        let entering = mode == .review && !reviewing
        reviewing = mode == .review
        self.mode = mode
        if reviewing { seedPath() }
        if entering { browser.cursor = current.isEmpty ? browser.cursor : current }
        if mode == .plan { focused = false }
    }

    // MARK: Layout

    /// What a trimmed tree keeps: files changed on the branch, the open file and the files of My path.
    private var relevant: Set<String> { Set(changes.keys).union([current]).union(visits.files) }

    func isRelevant(_ path: String) -> Bool { relevant.contains(path) }

    /// The `+N` of a trimmed folder: shows what trimming hid.
    func untrim(_ row: TreeRow) {
        browser.cursor = row.id
        browser.toggleTrim(in: layout)
    }

    private func outline(_ path: String) -> [Syntax.Symbol] {
        if let wb, wb.openPath == path { return Syntax.outline(wb.text, path: path) }
        if let cached = diskOutlines[path] { return cached }
        let symbols = root.flatMap { try? String(contentsOf: $0.appendingPathComponent(path), encoding: .utf8) }
            .map { Syntax.outline($0, path: path) } ?? []
        diskOutlines[path] = symbols
        return symbols
    }

    private func relayout() {
        guard !relaying else { return }
        relaying = true
        defer { relaying = false }
        var l = browser.layout(nodes, relevant: relevant, outline: outline, filter: filter)
        // Review's trimmed tree keeps just the functions a step landed in.
        if reviewing {
            let hits = Set(visits.visits.compactMap { v in v.symbolLine.map { "\(v.path)#\($0)" } })
            l.rows.removeAll { $0.symbol != nil && browser.isTrimmed($0.path) && !hits.contains($0.id) }
        }
        layout = l
        browser.settle(in: l)
    }

    var row: TreeRow? { layout.index(of: browser.cursor).map { layout.rows[$0] } }

    /// What a file is for: its module doc, first doc comment or first heading.
    func purpose(_ path: String) -> String {
        if let p = purposes[path] { return p }
        var found = ""
        if let root, let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) {
            lines: for line in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(12) {
                let l = line.trimmingCharacters(in: .whitespaces)
                for prefix in ["//!", "///", "# "] where l.hasPrefix(prefix) {
                    let s = l.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                    found = s.components(separatedBy: ". ").first ?? s
                    break lines
                }
            }
        }
        purposes[path] = found
        return found
    }

    // MARK: Opening and closing

    /// ⌘\: opens the tree with the keys on the open file, or closes it when it already has them. Review's stays.
    func toggle(in mode: WorkMode) {
        guard mode != .plan else { return }
        if shown(in: mode), focused { close(in: mode) } else { open(in: mode) }
    }

    func open(in mode: WorkMode) {
        if !shown(in: mode) {
            filter = ""
            browser.expanded.formUnion(FileTree.parents(of: current))
            browser.cursor = current
            isOpen = true
            refresh()
        }
        focused = true
    }

    func close(in mode: WorkMode) {
        if mode != .review { isOpen = false }
        leave()
    }

    /// Esc: the keys go back to the editor, the tree stays, a preview is dropped.
    func leave() {
        focused = false
        prompt = nil
        pending = ""
        dropPreview()
    }

    // MARK: Moving

    func move(_ delta: Int) { preview(browser.move(by: delta, in: layout)) }

    func jump(to index: Int) {
        guard layout.rows.indices.contains(index) else { return }
        browser.point(at: layout.rows[index])
        preview(browser.preview)
    }

    /// A click or the cursor sent to `row`.
    func point(at row: TreeRow) {
        browser.point(at: row)
        preview(browser.preview)
        if row.isFolder { browser.enter(row) }
    }

    /// → or l: a folder opens, a file is kept.
    func right() {
        guard let row else { return }
        if row.isFolder { browser.expanded.insert(row.path) } else { keep(row) }
    }

    /// ← h -: a folder folds; a symbol goes up to its file; a file with symbols folds them; anything else goes to its folder.
    func left() {
        guard let row else { return }
        if row.isFolder, browser.expanded.contains(row.path) { browser.expanded.remove(row.path); return }
        if row.symbol != nil { browser.cursor = row.path; return }
        if !row.isFolder, browser.showsSymbols(row.path) { browser.fold(.close, in: layout); return }
        let parent = (row.path as NSString).deletingLastPathComponent
        if layout.index(of: parent) != nil { browser.cursor = parent }
    }

    /// ↵ or o, and a double click.
    func enter(_ row: TreeRow? = nil) {
        guard let row = row ?? self.row else { return }
        keep(row)
    }

    private func keep(_ row: TreeRow) {
        guard let spot = browser.enter(row) else { return }
        keptPlace = nil
        shown = spot
        focused = false
        wb?.show(spot.path, line: spot.line)
        // The caret may already be there from the preview, so nothing else would record the step.
        if let wb { visit(path: spot.path, line: spot.line, text: wb.text) }
    }

    /// The chevron of a file or folder.
    func toggleFold(_ row: TreeRow) {
        if row.isFolder {
            if browser.expanded.remove(row.path) == nil { browser.expanded.insert(row.path) }
        } else {
            browser.toggleSymbols(of: row.path)
        }
    }

    func toggleSymbolsOfRow() { browser.toggleSymbols(in: layout) }

    /// P: the whole tree to its relevant files, or whole again; the cursor goes to the top.
    func trimAll() {
        browser.toggleTrimAll()
        browser.cursor = layout.rows.first?.id
    }

    // MARK: Preview

    private func preview(_ spot: TreeBrowser.Spot?) {
        guard let spot else { dropPreview(); return }
        guard spot != shown else { return }
        if keptPlace == nil { keptPlace = wb?.place }
        shown = spot
        wb?.show(spot.path, line: spot.line)
    }

    /// Back to the kept file, where it was left.
    func dropPreview() {
        browser.drop()
        shown = nil
        guard let place = keptPlace else { return }
        keptPlace = nil
        wb?.restore(place)
    }

    /// The workbench is going away: a preview has nothing to go back to in a model that is gone.
    func detach() {
        browser.drop()
        keptPlace = nil
        shown = nil
        focused = false
        prompt = nil
        pending = ""
        wb = nil
    }

    /// The previewed file was edited: it is the one you work in now.
    func adoptPreview() {
        guard browser.preview != nil else { return }
        browser.adoptPreview()
        keptPlace = nil
        shown = nil
        focused = false
        if let wb { visit(path: wb.openPath, line: wb.caretLine - 1, text: wb.text) }
    }

    // MARK: The filter prompt

    func setPrompt(_ text: String) {
        prompt = text
        filter = text
        browser.cursor = layout.rows.first?.id
    }

    /// ↵: the filter stays, the keys stay in the tree.
    func acceptPrompt() { prompt = nil }

    func cancelPrompt() {
        prompt = nil
        filter = ""
        browser.cursor = layout.rows.first?.id
    }
}
