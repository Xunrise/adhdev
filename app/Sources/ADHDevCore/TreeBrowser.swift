import Foundation

/// A file's type, for the icon beside its name.
public enum FileKind: String, Sendable, CaseIterable {
    case rust, java, swift, markdown, config, shell, web, text

    public static func of(_ path: String) -> FileKind {
        switch (path as NSString).pathExtension.lowercased() {
        case "rs": .rust
        case "java": .java
        case "swift": .swift
        case "md", "markdown": .markdown
        case "toml", "json", "yml", "yaml", "plist", "lock": .config
        case "sh", "zsh", "bash": .shell
        case "html", "css", "js", "ts": .web
        default: .text
        }
    }

    /// An SF Symbol name.
    public var systemImage: String {
        switch self {
        case .rust, .java, .swift, .web: "chevron.left.forwardslash.chevron.right"
        case .markdown, .text: "doc.text"
        case .config: "gearshape"
        case .shell: "terminal"
        }
    }
}

/// A row of the tree: a folder, a file, or one of a file's symbols shown under it.
public struct TreeRow: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case folder(open: Bool)
        case file(FileKind)
        case symbol(Syntax.Symbol)
    }

    public let kind: Kind
    /// The file or folder the row belongs to; for a symbol, its file.
    public let path: String
    public let name: String
    public let depth: Int
    /// Files trimming hides below a folder (the `+N`); 0 elsewhere.
    public let hidden: Int

    public var id: String { if case .symbol(let s) = kind { "\(path)#\(s.line)" } else { path } }
    public var isFolder: Bool { if case .folder = kind { true } else { false } }
    public var symbol: Syntax.Symbol? { if case .symbol(let s) = kind { s } else { nil } }
    /// Where opening the row lands: a symbol's line, else the file's top.
    public var line: Int { symbol?.line ?? 0 }
}

/// What the tree shows: its rows, and how many files trimming hides in all.
public struct TreeLayout: Equatable, Sendable {
    public var rows: [TreeRow]
    public var hiddenTotal: Int

    public static let empty = TreeLayout(rows: [], hiddenTotal: 0)

    public func index(of id: String?) -> Int? { id.flatMap { id in rows.firstIndex { $0.id == id } } }
}

/// The tree's state: what is folded, trimmed and previewed, and where the cursor is. Pure: the view feeds it the layout.
///
/// Selecting a file previews it in the editor without changing the file you are working in; ↵ or a click keeps it.
/// Symbols and trimming are on or off for the whole tree (`S`, `P`) with a per-file or per-folder exception (`s`/`za`, `p`).
public struct TreeBrowser: Equatable, Sendable {
    /// A file and a 0-based line in it.
    public struct Spot: Equatable, Sendable {
        public var path: String
        public var line: Int
        public init(_ path: String, line: Int = 0) { self.path = path; self.line = line }
    }

    public var expanded: Set<String> = []
    /// Row id the cursor is on.
    public var cursor: String?
    public private(set) var symbolsAll = false
    /// Files whose symbols are the opposite of `symbolsAll`.
    public private(set) var symbolsToggled: Set<String> = []
    public private(set) var trimAll = false
    /// Folders that flip the trim state of everything below them: with an odd number above it, a file is the opposite of `trimAll`.
    public private(set) var trimToggled: Set<String> = []
    /// The file ↵ or a click last kept: the one the editor works in.
    public private(set) var kept: String?
    /// A file the cursor passed over, shown in the editor until it is kept or dropped.
    public private(set) var preview: Spot?

    public init() {}

    /// What the editor shows: the preview, else the kept file.
    public var shown: Spot? { preview ?? kept.map { Spot($0) } }

    // MARK: Layout

    public func showsSymbols(_ path: String) -> Bool { symbolsAll != symbolsToggled.contains(path) }

    public func isTrimmed(_ path: String) -> Bool {
        let flips = trimToggled.filter { path.hasPrefix($0 + "/") }.count
        return trimAll != (flips % 2 == 1)
    }

    /// `relevant` files stay when trimmed, and the folders above them. `outline` gives a file's symbols. A `filter` replaces the
    /// folders with a flat list of the files whose path contains it (at most `Tuning.Tree.filterLimit`), named by their path.
    public func layout(_ nodes: [FileTree.Node], relevant: Set<String>, outline: (String) -> [Syntax.Symbol], filter: String = "") -> TreeLayout {
        func files(_ n: FileTree.Node) -> [FileTree.Node] { n.isDirectory ? n.children.flatMap(files) : [n] }
        func isHidden(_ f: FileTree.Node) -> Bool { isTrimmed(f.path) && !relevant.contains(f.path) }
        var rows: [TreeRow] = []
        func file(_ n: FileTree.Node, name: String, depth: Int) {
            rows.append(TreeRow(kind: .file(.of(n.path)), path: n.path, name: name, depth: depth, hidden: 0))
            guard showsSymbols(n.path) else { return }
            for s in outline(n.path) {
                rows.append(TreeRow(kind: .symbol(s), path: n.path, name: s.name, depth: depth + 1 + s.depth, hidden: 0))
            }
        }
        func walk(_ nodes: [FileTree.Node], depth: Int) {
            for n in nodes {
                if n.isDirectory {
                    let inside = files(n), below = inside.filter(isHidden).count
                    if below > 0 && below == inside.count { continue }
                    let open = expanded.contains(n.path)
                    rows.append(TreeRow(kind: .folder(open: open), path: n.path, name: n.name, depth: depth, hidden: below))
                    if open { walk(n.children, depth: depth + 1) }
                } else if !isHidden(n) {
                    file(n, name: n.name, depth: depth)
                }
            }
        }
        let all = nodes.flatMap(files)
        let query = filter.lowercased()
        if query.isEmpty {
            walk(nodes, depth: 0)
        } else {
            let hits = all.filter { $0.path.lowercased().contains(query) && !isHidden($0) }.sorted { $0.path < $1.path }
            for n in hits.prefix(Tuning.Tree.filterLimit) { file(n, name: n.path, depth: 0) }
        }
        return TreeLayout(rows: rows, hiddenTotal: all.filter(isHidden).count)
    }

    // MARK: Cursor, preview, keep

    private mutating func select(_ row: TreeRow) {
        cursor = row.id
        guard !row.isFolder else { return }
        // The kept file at its top is already what the editor shows.
        preview = row.path == kept && row.symbol == nil ? nil : Spot(row.path, line: row.line)
    }

    /// j / k: moves the cursor and previews what it lands on. A folder leaves the preview as it was.
    @discardableResult
    public mutating func move(by delta: Int, in layout: TreeLayout) -> Spot? {
        guard !layout.rows.isEmpty else { return nil }
        let at = layout.index(of: cursor) ?? (delta > 0 ? -1 : layout.rows.count)
        select(layout.rows[min(max(0, at + delta), layout.rows.count - 1)])
        return preview
    }

    /// A click on a row, or the cursor moved to it by other means: previews it, like the cursor passing over.
    public mutating func point(at row: TreeRow) { select(row) }

    /// ↵ or a click: keeps the file (at the symbol's line) and returns where to open it; a folder folds or unfolds.
    @discardableResult
    public mutating func enter(_ row: TreeRow) -> Spot? {
        cursor = row.id
        if row.isFolder {
            if expanded.remove(row.path) == nil { expanded.insert(row.path) }
            return nil
        }
        kept = row.path
        preview = nil
        return Spot(row.path, line: row.line)
    }

    /// Esc: the editor goes back to the kept file.
    public mutating func drop() { preview = nil }

    /// The previewed file was edited: it is the one you work in now.
    public mutating func adoptPreview() {
        guard let p = preview else { return }
        kept = p.path
        preview = nil
    }

    /// A file opened from outside the tree (a jump, a problem): kept, and its folders unfolded.
    public mutating func didOpen(_ path: String) {
        kept = path
        preview = nil
        expanded.formUnion(FileTree.parents(of: path))
    }

    // MARK: Folds and trimming

    public enum Fold { case toggle, open, close }

    /// za / zo / zc on the cursor's row: a folder folds; a file, or one of its symbols, shows or hides the file's symbols.
    public mutating func fold(_ how: Fold, in layout: TreeLayout) {
        guard let row = layout.index(of: cursor).map({ layout.rows[$0] }) else { return }
        if row.isFolder {
            let open = how == .toggle ? !expanded.contains(row.path) : how == .open
            if open { expanded.insert(row.path) } else { expanded.remove(row.path) }
            return
        }
        let want = how == .toggle ? !showsSymbols(row.path) : how == .open
        if showsSymbols(row.path) != want { toggleSymbolsFlag(row.path) }
        // Hiding from a symbol row takes the cursor up to its file.
        if !want { cursor = row.path }
    }

    /// The chevron of a file: its symbols, shown or hidden, with the cursor where it is.
    public mutating func toggleSymbols(of path: String) { toggleSymbolsFlag(path) }

    /// Shows these files' symbols, leaving the others as they are.
    public mutating func showSymbols(of paths: some Sequence<String>) {
        for p in paths where !showsSymbols(p) { toggleSymbolsFlag(p) }
    }

    private mutating func toggleSymbolsFlag(_ path: String) {
        if symbolsToggled.remove(path) == nil { symbolsToggled.insert(path) }
    }

    /// s: the symbols of the cursor's file.
    public mutating func toggleSymbols(in layout: TreeLayout) {
        guard let row = layout.index(of: cursor).map({ layout.rows[$0] }), !row.isFolder else { return }
        fold(.toggle, in: layout)
    }

    /// S: every file's symbols, or none, forgetting the per-file choices.
    public mutating func toggleSymbolsAll() {
        symbolsAll.toggle()
        symbolsToggled = []
    }

    /// p: trims the cursor's folder (a file's own folder) to its relevant files, or shows it whole again. The cursor goes to that folder.
    public mutating func toggleTrim(in layout: TreeLayout) {
        guard let row = layout.index(of: cursor).map({ layout.rows[$0] }) else { return }
        let folder = row.isFolder ? row.path : (row.path as NSString).deletingLastPathComponent
        // The root has no row; a toggle above every path flips the whole tree, like P.
        if folder.isEmpty { toggleTrimAll(); return }
        if trimToggled.remove(folder) == nil { trimToggled.insert(folder) }
        cursor = folder
    }

    /// P: the whole tree to its relevant files, or whole again, forgetting the per-folder choices.
    public mutating func toggleTrimAll() {
        trimAll.toggle()
        trimToggled = []
    }

    /// After the layout changed under the cursor (a trim, a fold): a row that is gone moves to its nearest folder that shows.
    public mutating func settle(in layout: TreeLayout) {
        guard layout.index(of: cursor) == nil else { return }
        let path = cursor.map { String($0.split(separator: "#", maxSplits: 1)[0]) } ?? ""
        let up = ([path] + FileTree.parents(of: path).sorted { $0.count > $1.count }).first { p in layout.rows.contains { $0.id == p } }
        cursor = up ?? layout.rows.first?.id
    }
}

/// The files and functions you visited in a ticket, in order: "My path".
public struct VisitPath: Equatable, Sendable {
    public struct Visit: Equatable, Sendable {
        public let path: String
        /// The enclosing symbol's first line, nil before the first one or in a file without symbols.
        public let symbolLine: Int?

        var rowID: String { symbolLine.map { "\(path)#\($0)" } ?? path }
    }

    public private(set) var visits: [Visit] = []
    /// Steps that fell off the front: `visits[i]` is step `dropped + i` of the whole walk.
    public private(set) var dropped = 0

    public init() {}

    /// Records being at `line` (0-based) of `path`. The same file and symbol twice in a row is one step; only the last
    /// `Tuning.Tree.pathSteps` steps are kept.
    public mutating func record(path: String, line: Int, symbols: [Syntax.Symbol]) {
        let visit = Visit(path: path, symbolLine: Syntax.enclosing(line: line, in: symbols)?.line)
        guard visits.last != visit else { return }
        visits.append(visit)
        if visits.count > Tuning.Tree.pathSteps {
            dropped += visits.count - Tuning.Tree.pathSteps
            visits.removeFirst(visits.count - Tuning.Tree.pathSteps)
        }
    }

    public var files: Set<String> { Set(visits.map(\.path)) }

    /// Where each step is drawn: the row of its symbol when the symbols show, else its file's row, else the nearest folder
    /// above it that shows. A step whose file is hidden by trimming has no mark.
    public func marks(in layout: TreeLayout) -> [(step: Int, row: Int)] {
        let index = Dictionary(layout.rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        return visits.enumerated().compactMap { step, v in
            let candidates = [v.rowID, v.path] + FileTree.parents(of: v.path).sorted { $0.count > $1.count }
            return candidates.lazy.compactMap { index[$0] }.first.map { (step, $0) }
        }
    }
}

/// One `VisitPath` per mode: Code and Review each walk the ticket on their own, and only Review draws its path.
public struct VisitPaths: Equatable, Sendable {
    private var byMode: [WorkMode: VisitPath] = [:]

    public init() {}

    public subscript(mode: WorkMode) -> VisitPath { byMode[mode] ?? VisitPath() }

    public mutating func record(mode: WorkMode, path: String, line: Int, symbols: [Syntax.Symbol]) {
        byMode[mode, default: VisitPath()].record(path: path, line: line, symbols: symbols)
    }
}
