import ADHDevCore
import SwiftUI

/// The file tree's state on screen: whether it shows, who has the keys, the parsed outlines of the files it lists.
/// The rules (preview, keep, folds, trimming) are `TreeBrowser`'s.
@MainActor @Observable
final class TreeModel {
    var browser = TreeBrowser()
    /// The workbench shell's tool state: `treeShown` is whether the tree is open (⌘\\, ␣f).
    @ObservationIgnored weak var ws: WorkspaceStore?
    var isOpen: Bool {
        get { ws?.treeShown ?? false }
        set { ws?.treeShown = newValue }
    }
    /// Review keeps it on screen and draws the visit path beside the rows.
    var pinned = false
    /// The keys go to the tree, not the editor.
    var focused = false

    private(set) var nodes: [FileTree.Node] = []
    @ObservationIgnored private var nodesFor: [String] = []
    @ObservationIgnored private var outlines: [String: (stamp: Date?, symbols: [Syntax.Symbol])] = [:]
    @ObservationIgnored private var pendingZ = false
    /// Where the caret was in the kept file when a preview took the editor, to put it back.
    @ObservationIgnored private var keptCaret: Int?

    var visible: Bool { isOpen || pinned }

    func sync(files: [String]) {
        guard files != nodesFor else { return }
        nodesFor = files
        nodes = FileTree.build(files)
        browser.expanded.formUnion(nodes.flatMap(Self.folders))
    }

    private static func folders(_ n: FileTree.Node) -> [String] { n.isDirectory ? [n.path] + n.children.flatMap(folders) : [] }

    /// The open buffer's own outline, else the file as saved, parsed once per modification time.
    func outline(_ path: String, wb: WorkbenchModel) -> [Syntax.Symbol] {
        if path == wb.openPath { return wb.outline }
        guard Syntax.language(for: path) != nil, let root = wb.root else { return [] }
        let url = root.appendingPathComponent(path)
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if let c = outlines[path], c.stamp == stamp { return c.symbols }
        let symbols = (try? String(contentsOf: url, encoding: .utf8)).map { Syntax.outline($0, path: path) } ?? []
        outlines[path] = (stamp, symbols)
        return symbols
    }

    /// What stays when the tree is trimmed: the file you work in, where you have been, and the files the ticket's units name.
    func relevant(wb: WorkbenchModel, ladder: LadderModel) -> Set<String> {
        var out = wb.visits.files.union(ladder.units.flatMap(\.files))
        out.insert(wb.openPath)
        if let k = browser.kept { out.insert(k) }
        return out
    }

    func layout(wb: WorkbenchModel, ladder: LadderModel) -> TreeLayout {
        browser.layout(nodes, relevant: relevant(wb: wb, ladder: ladder)) { outline($0, wb: wb) }
    }

    // MARK: Showing and leaving

    /// The tree was opened: it has the keys, the cursor on the file you work in.
    func show(wb: WorkbenchModel) {
        focused = true
        if browser.cursor == nil { browser.cursor = browser.kept ?? wb.openPath }
    }

    func close(wb: WorkbenchModel) {
        isOpen = false
        leave(wb: wb)
    }

    /// Esc: the preview goes, the editor shows the kept file again and has the keys.
    func leave(wb: WorkbenchModel) {
        browser.drop()
        showShown(wb: wb)
        focused = false
        wb.focusEditor()
    }

    /// A file opened from outside the tree.
    func opened(_ path: String, wb: WorkbenchModel) {
        guard !wb.previewing, !path.isEmpty else { return }
        browser.didOpen(path)
    }

    /// Edited while previewing: it is the file you work in now.
    func edited(wb: WorkbenchModel) {
        browser.adoptPreview()
        wb.adoptPreview()
    }

    /// The editor shows what the browser says: the preview, else the kept file.
    private func showShown(wb: WorkbenchModel) {
        guard let s = browser.shown else { return }
        if browser.preview == nil {
            if s.path != wb.openPath || wb.previewing { wb.preview(s.path, offset: keptCaret) }
            keptCaret = nil
        } else {
            if keptCaret == nil, wb.openPath == browser.kept { keptCaret = wb.caret }
            wb.preview(s.path, line: s.line)
        }
    }

    // MARK: Keys and clicks

    func click(_ row: TreeRow, wb: WorkbenchModel) {
        if browser.enter(row) == nil { return }   // a folder
        keep(wb: wb, row: row)
    }

    private func keep(wb: WorkbenchModel, row: TreeRow) {
        keptCaret = nil
        wb.keep(row.path, line: row.line)
        focused = false
    }

    func key(_ press: KeyPress, wb: WorkbenchModel, ladder: LadderModel) -> KeyPress.Result {
        let layout = layout(wb: wb, ladder: ladder)
        let row = browser.cursor.flatMap { layout.index(of: $0) }.map { layout.rows[$0] }
        let afterZ = pendingZ
        pendingZ = false
        if afterZ {
            switch press.characters {
            case "a": browser.fold(.toggle, in: layout)
            case "o": browser.fold(.open, in: layout)
            case "c": browser.fold(.close, in: layout)
            default: return .handled
            }
            return .handled
        }
        switch (press.key, press.characters) {
        case (.escape, _): leave(wb: wb)
        case (.return, _): if let row { if browser.enter(row) != nil { keep(wb: wb, row: row) } }
        case (.downArrow, _), (_, "j"): move(1, layout, wb)
        case (.upArrow, _), (_, "k"): move(-1, layout, wb)
        case (.rightArrow, _), (_, "l"): right(row, layout, wb)
        case (.leftArrow, _), (_, "h"): left(row, layout)
        case (_, "z"): pendingZ = true
        case (_, "s"): browser.toggleSymbols(in: layout)
        case (_, "S"): browser.toggleSymbolsAll()
        case (_, "p"): browser.toggleTrim(in: layout); settle(wb: wb, ladder: ladder)
        case (_, "P"): browser.toggleTrimAll(); settle(wb: wb, ladder: ladder)
        case (_, "q"): if pinned { leave(wb: wb) } else { close(wb: wb) }
        default: return .ignored
        }
        return .handled
    }

    private func move(_ d: Int, _ layout: TreeLayout, _ wb: WorkbenchModel) {
        browser.move(by: d, in: layout)
        showShown(wb: wb)
    }

    /// l on a folder opens it, on a file keeps it.
    private func right(_ row: TreeRow?, _ layout: TreeLayout, _ wb: WorkbenchModel) {
        guard let row else { return }
        if row.isFolder { browser.fold(.open, in: layout) } else if browser.enter(row) != nil { keep(wb: wb, row: row) }
    }

    /// h closes an open folder, else goes up to the folder (a symbol goes up to its file).
    private func left(_ row: TreeRow?, _ layout: TreeLayout) {
        guard let row else { return }
        if row.isFolder, case .folder(open: true) = row.kind { browser.fold(.close, in: layout); return }
        let up = row.symbol != nil ? row.path : (row.path as NSString).deletingLastPathComponent
        if layout.index(of: up) != nil { browser.cursor = up }
    }

    private func settle(wb: WorkbenchModel, ladder: LadderModel) {
        browser.settle(in: layout(wb: wb, ladder: ladder))
    }
}

/// The tree over the editor's left margin. It never moves the editor and stays open while you edit; in Review the
/// visit path runs beside its rows.
struct TreeOverlay: View {
    let tree: TreeModel
    let wb: WorkbenchModel
    let ladder: LadderModel
    @Environment(\.skin) private var skin
    @FocusState private var keyed: Bool

    private var rowH: CGFloat { CGFloat(Tuning.Tree.rowHeight) }

    var body: some View {
        let layout = tree.layout(wb: wb, ladder: ladder)
        let marks = tree.pinned ? wb.visits.marks(in: layout) : []
        let pathW = tree.pinned ? CGFloat(max(wb.visits.visits.count, 1)) * CGFloat(Tuning.Tree.stepWidth) + 14 : 0
        VStack(alignment: .leading, spacing: 0) {
            header(layout)
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(layout.rows) { row in rowView(row, layout).id(row.id) }
                        }
                        .frame(width: CGFloat(tree.pinned ? Tuning.Tree.reviewWidth : Tuning.Shell.treeWidth))
                        if tree.pinned { pathCanvas(marks, rows: layout.rows.count).frame(width: pathW, height: CGFloat(layout.rows.count) * rowH) }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: tree.browser.cursor) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
        .frame(width: CGFloat(tree.pinned ? Tuning.Tree.reviewWidth : Tuning.Shell.treeWidth) + pathW)
        .focusable()
        .focusEffectDisabled()
        .focused($keyed)
        .onKeyPress(phases: [.down, .repeat]) { tree.key($0, wb: wb, ladder: ladder) }
        .onChange(of: tree.focused) { _, f in keyed = f }
        .onChange(of: keyed) { _, k in tree.focused = k }
        .onAppear { keyed = tree.focused }
        .onChange(of: wb.dirty) { _, d in if d { tree.edited(wb: wb) } }
        .onChange(of: wb.openPath) { _, p in tree.opened(p, wb: wb) }
    }

    // MARK: Header

    private func header(_ layout: TreeLayout) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(wb.repoName).font(skin.font(.code, 11.5, .semibold)).foregroundColor(skin.ink.ink.opacity(tree.focused ? 1 : skin.dim(0.6))).lineLimit(1)
                Spacer(minLength: 0)
                if layout.hiddenTotal > 0 {
                    Text("+\(layout.hiddenTotal) hidden").font(skin.font(.label, 10)).opacity(skin.dim(0.5))
                }
                if tree.browser.trimAll { Text("P").font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary) }
            }
            if tree.pinned {
                HStack(spacing: 12) {
                    Text("My path").font(skin.font(.label, 11, .semibold)).padding(.bottom, 3)
                        .overlay(alignment: .bottom) { Rectangle().fill(skin.ink.primary).frame(height: 2) }
                    // No data source for these yet.
                    Text("Claude").font(skin.font(.label, 11)).opacity(skin.dim(0.3)).help("No data yet")
                    Text("Team").font(skin.font(.label, 11)).opacity(skin.dim(0.3)).help("No data yet")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }

    // MARK: Rows

    private func rowView(_ row: TreeRow, _ layout: TreeLayout) -> some View {
        let isCursor = tree.browser.cursor == row.id
        let isKept = !row.isFolder && row.symbol == nil && row.path == tree.browser.kept && tree.browser.preview == nil
        let isPreview = row.symbol == nil && !row.isFolder && row.path == tree.browser.preview?.path
        return HStack(spacing: 5) {
            icon(row)
            Text(row.name).font(skin.font(.code, row.symbol == nil ? 12 : 11, isKept ? .bold : .regular))
                .foregroundColor(row.symbol == nil ? skin.ink.ink : skin.ink.ink.opacity(skin.dim(0.7)))
                .italic(isPreview).lineLimit(1)
            Spacer(minLength: 0)
            if row.hidden > 0 { Text("+\(row.hidden)").font(skin.font(.label, 10)).opacity(skin.dim(0.5)) }
        }
        .padding(.leading, 8 + CGFloat(row.depth) * CGFloat(Tuning.Tree.indent)).padding(.trailing, 6)
        .frame(height: rowH)
        .background(isCursor ? skin.ink.primary.opacity(tree.focused ? 0.22 : 0.1) : (isKept ? skin.ink.primary.opacity(0.1) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { tree.click(row, wb: wb) }
    }

    @ViewBuilder private func icon(_ row: TreeRow) -> some View {
        switch row.kind {
        case .folder(let open):
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9)).frame(width: 12).opacity(0.6)
        case .file(let kind):
            Image(systemName: kind.systemImage).font(.system(size: 10)).frame(width: 12).foregroundColor(color(kind))
        case .symbol(let s):
            Text(glyph(s.kind)).font(skin.font(.code, 9, .heavy)).frame(width: 12).opacity(0.6)
        }
    }

    private func color(_ kind: FileKind) -> Color {
        switch kind {
        case .rust, .java, .swift, .web: skin.ink.primary
        case .config: skin.ink.warn
        case .shell: skin.ink.good
        case .markdown, .text: skin.ink.ink.opacity(0.5)
        }
    }

    private func glyph(_ kind: Syntax.Symbol.Kind) -> String {
        switch kind {
        case .function: "ƒ"
        case .type: "T"
        case .enumeration: "E"
        case .trait: "I"
        case .impl: "∷"
        case .module: "M"
        case .constant: "C"
        case .macro: "!"
        }
    }

    // MARK: Visit path

    /// One column per step, a dot on the row it landed on, joined in order; the last step is ringed.
    private func pathCanvas(_ marks: [(step: Int, row: Int)], rows: Int) -> some View {
        let w = CGFloat(Tuning.Tree.stepWidth), h = rowH
        return Canvas { ctx, _ in
            let pts = marks.map { CGPoint(x: 10 + CGFloat($0.step) * w, y: CGFloat($0.row) * h + h / 2) }
            var line = Path()
            for (i, p) in pts.enumerated() { if i == 0 { line.move(to: p) } else { line.addLine(to: p) } }
            ctx.stroke(line, with: .color(skin.ink.primary.opacity(0.5)), lineWidth: 1.5)
            for p in pts { ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(skin.ink.primary)) }
            if let last = pts.last { ctx.stroke(Path(ellipseIn: CGRect(x: last.x - 6, y: last.y - 6, width: 12, height: 12)), with: .color(skin.ink.primary), lineWidth: 1.5) }
        }
    }
}
