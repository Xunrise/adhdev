import ADHDevCore
import SwiftUI

/// The file tree, docked over the editor's left margin: the editor keeps its place.
struct TreePanel: View {
    let tree: TreeModel
    private let rowH = CGFloat(Tuning.Tree.rowHeight)

    var body: some View {
        let rows = tree.layout.rows
        let treeW = Skin.fileTreeW
        let selected = tree.row
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tree.rootName).font(Skin.mono(11.5, .semibold)).foregroundStyle(tree.focused ? Skin.ink : Skin.dim)
                Spacer()
                if !tree.filter.isEmpty { Text("⌕ \(tree.filter)").font(Skin.caption).foregroundStyle(Skin.blue) }
                if tree.browser.trimAll { Text("relevant only · P").font(Skin.micro).foregroundStyle(Skin.faint) }
            }
            .padding(.horizontal, 10).frame(height: 30)
            ScrollViewReader { proxy in
                ScrollView {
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
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                .onChange(of: tree.browser.cursor, initial: true) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            }
            // What the selected file is for.
            VStack(alignment: .leading, spacing: 6) {
                if let s = selected, !s.isFolder, tree.focused {
                    Text(tree.purpose(s.path)).font(Skin.caption).foregroundStyle(Skin.dim).lineLimit(3)
                }
            }
            .padding(10)
        }
        .padding(.horizontal, 6)
        .frame(width: treeW)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Skin.win)
        .overlay(alignment: .trailing) { Rectangle().fill(Skin.line).frame(width: 1) }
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
