import ADHDevCore
import SwiftUI

/// The file tree, docked over the editor's left margin: the editor keeps its place. In Review it stays on screen and
/// the ticket's visit path is drawn beside its rows.
struct TreePanel: View {
    let tree: TreeModel
    let review: Bool
    private let rowH = CGFloat(Tuning.Tree.rowHeight)
    private let stepW = CGFloat(Tuning.Tree.stepWidth)

    var body: some View {
        let rows = tree.layout.rows
        // Review narrows the tree so the tree and the graph together fit the margin beside the centred editor.
        let treeW = review ? CGFloat(Tuning.Tree.reviewWidth) : Skin.fileTreeW
        let steps = review && tree.graph == 0 ? tree.visits.marks(in: tree.layout) : []
        let graphW = review ? CGFloat(max(tree.graph == 0 ? tree.visits.visits.count : 0, 1)) * stepW + 14 : 0
        let selected = tree.row
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tree.rootName).font(Skin.mono(11.5, .semibold)).foregroundStyle(tree.focused ? Skin.ink : Skin.dim)
                Spacer()
                if !tree.filter.isEmpty { Text("⌕ \(tree.filter)").font(Skin.caption).foregroundStyle(Skin.blue) }
                if tree.browser.trimAll { Text("relevant only · P").font(Skin.micro).foregroundStyle(Skin.faint) }
            }
            .padding(.horizontal, 10).frame(height: 30)
            if review { tabs }
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { r in
                                row(r, selected: r.id == tree.browser.cursor)
                                    .frame(width: treeW - 12, height: rowH, alignment: .leading)
                                    .id(r.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { tree.focused = true; tree.point(at: r); if !r.isFolder { tree.enter(r) } }
                                    .onTapGesture { tree.focused = true; tree.point(at: r) }
                            }
                        }
                        if review, tree.graph == 0, !steps.isEmpty {
                            canvas(steps)
                                .frame(width: graphW, height: CGFloat(rows.count) * rowH)
                                .offset(x: treeW - 12)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                .onChange(of: tree.browser.cursor, initial: true) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            }
            // What the selected file is for, and the graph's legend.
            VStack(alignment: .leading, spacing: 6) {
                if let s = selected, !s.isFolder, tree.focused {
                    Text(tree.purpose(s.path)).font(Skin.caption).foregroundStyle(Skin.dim).lineLimit(3)
                }
                if review, tree.graph != 0 || tree.visits.visits.isEmpty {
                    Text(TreeModel.graphs[tree.graph].empty).font(Skin.caption).foregroundStyle(Skin.dim)
                }
                if review { legend("●", Skin.blue, "visited") }
            }
            .padding(10)
        }
        .padding(.horizontal, 6)
        .frame(width: treeW + graphW)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Skin.win)
        .overlay(alignment: .trailing) { Rectangle().fill(Skin.line).frame(width: 1) }
    }

    /// My path, Claude and Team over the graph.
    private var tabs: some View {
        HStack(spacing: 12) {
            ForEach(Array(TreeModel.graphs.enumerated()), id: \.offset) { i, g in
                Text(g.name).font(Skin.sans(11.5, i == tree.graph ? .semibold : .regular))
                    .foregroundStyle(i == tree.graph ? Skin.ink : Skin.dim)
                    .padding(.bottom, 5)
                    .overlay(alignment: .bottom) { if i == tree.graph { Rectangle().fill(Skin.blue).frame(height: 2) } }
                    .onTapGesture { tree.graph = i }
            }
            Spacer()
            Kbd("␣g").font(Skin.caption)
        }
        .padding(.horizontal, 10).padding(.bottom, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Skin.line).frame(height: 1) }
    }

    private func row(_ r: TreeRow, selected: Bool) -> some View {
        let change = tree.changes[r.path]
        let current = r.path == tree.current && r.symbol == nil
        let nameColor: Color = switch change { case .added: Skin.green; case .modified: Skin.amber; case nil: Skin.ink }
        return HStack(spacing: 5) {
            if r.symbol != nil {
                Text("ƒ").font(Skin.mono(10.5)).foregroundStyle(Skin.purple).frame(width: 14)
                Text(r.name).font(Skin.mono(11)).foregroundStyle(Skin.soft).lineLimit(1)
            } else {
                let open = tree.browser.expanded.contains(r.path)
                let symbolsOpen = tree.browser.showsSymbols(r.path)
                let chevron = r.isFolder ? (open ? "▾" : "▸") : symbolsOpen ? "▾" : tree.isRelevant(r.path) ? "▸" : " "
                Text(chevron).font(Skin.sans(9)).foregroundStyle(r.isFolder ? Skin.dim : Skin.faint).frame(width: 9)
                    .contentShape(Rectangle())
                    .onTapGesture { tree.toggleFold(r) }
                let (icon, tint) = TreeIcon.of(r.path, folder: r.isFolder, open: open)
                Image(systemName: icon).font(Skin.sans(10.5)).foregroundStyle(tint).frame(width: 14)
                Text(r.name).font(Skin.mono(11.5)).foregroundStyle(r.isFolder ? Skin.soft : nameColor).lineLimit(1).truncationMode(.middle)
                if current { Text("●").font(Skin.sans(7)).foregroundStyle(Skin.blue) }
                if tree.wb?.wish.cycle?.files.contains(r.path) == true {
                    Text("⚙").font(Skin.sans(9)).foregroundStyle(Skin.blue).help("changed by the last wishlang cycle")
                }
                if r.hidden > 0 {
                    Text("+\(r.hidden)").font(Skin.micro).foregroundStyle(Skin.faint)
                        .help("\(r.hidden) not relevant here · p shows them")
                        .onTapGesture { tree.untrim(r) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 6 + CGFloat(r.depth) * CGFloat(Tuning.Tree.indent) + (r.symbol != nil ? 9 : 0)).padding(.trailing, 6)
        .frame(maxHeight: .infinity)
        .background(selected ? (tree.focused ? Skin.cardSelected : Skin.card) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected && tree.focused ? Skin.blue : .clear, lineWidth: 1))
    }

    private func legend(_ g: String, _ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Text(g).foregroundStyle(c); Text(t).foregroundStyle(Skin.dim) }.font(Skin.micro)
    }

    /// One column per step; a curve joins each step to the last, and the latest has a ring.
    private func canvas(_ steps: [(step: Int, row: Int)]) -> some View {
        Canvas { ctx, size in
            let pt = { (i: Int) in CGPoint(x: 10 + CGFloat(i) * stepW + stepW / 2, y: CGFloat(steps[i].row) * rowH + rowH / 2) }
            // Faint guides on the rows the path touches, so a dot reads against its row.
            for r in Set(steps.map(\.row)) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: CGFloat(r) * rowH + rowH / 2))
                p.addLine(to: CGPoint(x: size.width, y: CGFloat(r) * rowH + rowH / 2))
                ctx.stroke(p, with: .color(Skin.line.opacity(0.7)), lineWidth: 1)
            }
            for i in steps.indices.dropFirst() {
                var p = Path()
                let a = pt(i - 1), b = pt(i)
                p.move(to: a)
                p.addCurve(to: b, control1: CGPoint(x: (a.x + b.x) / 2, y: a.y), control2: CGPoint(x: (a.x + b.x) / 2, y: b.y))
                ctx.stroke(p, with: .color(Skin.blue), style: StrokeStyle(lineWidth: 1.6))
            }
            for i in steps.indices {
                let c = pt(i)
                let r = CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)
                ctx.fill(Path(ellipseIn: r), with: .color(Skin.blue))
                ctx.stroke(Path(ellipseIn: r), with: .color(Skin.blue), lineWidth: 1.4)
                if i == steps.count - 1 {
                    ctx.stroke(Path(ellipseIn: r.insetBy(dx: -3, dy: -3)), with: .color(Skin.blue.opacity(0.5)), lineWidth: 2)
                }
                ctx.draw(Text("\(i + 1)").font(Skin.sans(7.5, .bold)).foregroundStyle(Skin.onAccent), at: c)
            }
        }
    }
}

/// An SF Symbol and tint by file type, as the design draws them.
enum TreeIcon {
    static func of(_ path: String, folder: Bool, open: Bool) -> (String, Color) {
        if folder { return (open ? "folder.fill" : "folder", Skin.blue.opacity(0.8)) }
        let name = (path as NSString).lastPathComponent.lowercased()
        switch (name as NSString).pathExtension {
        case "swift": return ("swift", Skin.tintSwift)
        case "rs": return ("gearshape.2", Skin.tintRust)
        case "ts", "tsx", "js", "jsx", "mjs": return ("curlybraces", Skin.tintScript)
        case "py": return ("chevron.left.forwardslash.chevron.right", Skin.tintWeb)
        case "json", "toml", "yml", "yaml", "plist", "lock": return ("slider.horizontal.3", Skin.soft)
        case "md", "txt": return ("doc.text", Skin.soft)
        case "sh", "zsh": return ("terminal", Skin.green)
        case "html", "css": return ("globe", Skin.tintWeb)
        case "png", "jpg", "svg", "icns": return ("photo", Skin.tintImage)
        case "sql": return ("cylinder", Skin.tintWeb)
        default: return (name.hasPrefix(".") ? "eye.slash" : "doc", Skin.dim)
        }
    }
}
