import ADHDevCore
import SwiftUI

/// The workbench: header, run toolbar, file tree, editor, hover strip, and the Output / Problems panel.
struct WorkbenchScreen: View {
    let ticket: String?
    @Environment(\.skin) private var skin
    @Environment(Navigator.self) private var nav
    @Environment(FightStore.self) private var fights
    @State private var model = WorkbenchModel()
    @State private var ladder = LadderModel()
    @State private var shape = ShapeModel()
    @State private var expanded: Set<String> = []
    @State private var key = ""

    var body: some View {
        Group {
            if let ticket { workbench(ticket) } else { picker }
        }
        .task(id: ticket) {
            guard let ticket else { return }
            model.onQuit = { if !nav.swipeBack() { nav.go(.home) } }
            await model.load(ticket: ticket)
            ladder.onTick = { [model] in model.reloadFromDisk() }
            await ladder.load(ticket: ticket)
            #if DEBUG
            ladder.applyDebug(ProcessInfo.processInfo.environment, wb: model, shape: shape, fights: fights)
            #endif
        }
        .onDisappear { model.stop(); ladder.stop() }
    }

    /// No ticket yet: name one.
    private var picker: some View {
        VStack(spacing: 14) {
            Text("Open a ticket's workbench").font(skin.font(.title, 20, .bold))
            HStack {
                TextField("Ticket key, e.g. ADH-4", text: $key).textFieldStyle(.roundedBorder).frame(width: 220)
                    .onSubmit { open() }
                NavButton(label: "Open", enabled: !key.trimmingCharacters(in: .whitespaces).isEmpty) { open() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func open() { nav.go(.workbench(key.trimmingCharacters(in: .whitespaces).uppercased())) }

    private func workbench(_ ticket: String) -> some View {
        VStack(spacing: 0) {
            header(ticket)
            Divider().overlay(skin.ink.ink.opacity(0.1))
            if let e = model.error { Text(e).font(skin.font(.label, 11)).foregroundColor(skin.ink.danger).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
            HStack(spacing: 0) {
                fileTree.frame(width: 210)
                Divider().overlay(skin.ink.ink.opacity(0.1))
                VStack(spacing: 0) {
                    zoomBar
                    Divider().overlay(skin.ink.ink.opacity(0.1))
                    switch ladder.center {
                    case .route: UnitRouteView(ladder: ladder)
                    case .shape: ShapeView(shape: shape, project: model.project ?? model.repoName, repo: model.repoName) { ladder.center = .editor }
                    case .editor:
                        CodeEditor(model: model, skin: skin)
                        if model.projection == nil { VimBar(vim: model.vim) }
                        hoverStrip
                        if model.panel != nil { Divider().overlay(skin.ink.ink.opacity(0.1)); bottomPanel.frame(height: 190) }
                    }
                }
                Divider().overlay(skin.ink.ink.opacity(0.1))
                LadderColumn(ladder: ladder, wb: model, shape: shape).frame(width: 340)
            }
        }
        .background { shortcuts }
    }

    /// Hidden buttons carry the shortcuts (keyboardShortcut only fires on a real Button, and works while the editor has focus).
    private var shortcuts: some View {
        Group {
            Button("") { model.save() }.keyboardShortcut("s", modifiers: .command)
            Button("") { Task { if !ladder.automatic, ladder.current?.runnable == true { await ladder.runCurrent(in: model) } else { await model.run(.unit) } } }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { Task { await model.run(.check) } }.keyboardShortcut("b", modifiers: .command)
            ForEach(Zoom.allCases, id: \.self) { z in
                Button("") { model.zoom = z }.keyboardShortcut(KeyEquivalent(Character("\(z.rawValue + 1)")), modifiers: .command)
            }
        }
        .opacity(0).allowsHitTesting(false)
    }

    // MARK: Zoom bar

    /// ⌘1 to ⌘4, and where the pseudocode on screen came from.
    private var zoomBar: some View {
        HStack(spacing: 8) {
            ForEach(Zoom.allCases, id: \.self) { z in
                Chip(label: "\(z.label) ⌘\(z.rawValue + 1)", on: ladder.center == .editor && model.zoom == z, color: skin.ink.primary) { ladder.center = .editor; model.zoom = z }
            }
            Chip(label: "Route", on: ladder.center == .route, color: skin.ink.primary) { ladder.center = ladder.center == .route ? .editor : .route }
            Spacer()
            if ladder.center == .editor, model.zoom != .code { Text(model.pseudoSource).font(skin.font(.label, 11)).opacity(skin.dim(0.6)).lineLimit(1) }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    // MARK: Header and toolbar

    private func header(_ ticket: String) -> some View {
        HStack(spacing: 14) {
            Text(ticket).font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.primary)
            Text(model.repoName).font(skin.font(.label, 11)).opacity(skin.dim(0.5))
            Text(model.openPath + (model.dirty ? " ●" : "")).font(skin.font(.code, 12, .semibold)).lineLimit(1)
            Spacer()
            toolbar
            Text(model.languageState).font(skin.font(.label, 11)).opacity(skin.dim(0.6)).lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            runButton(.unit, "⌘R")
            runButton(.check, "⌘B")
            runButton(.test, nil)
            runButton(.lint, nil)
            if let r = model.running {
                ProgressView().controlSize(.small)
                Text("\(r.label)…").font(skin.font(.label, 11)).opacity(skin.dim(0.6))
            } else if let l = model.last {
                Button { model.panel = model.panel == .output ? nil : .output } label: {
                    Text("\(l.result.ok ? "✓" : "✕") \(l.kind.label) \(String(format: "%.1fs", l.result.secs))")
                        .font(skin.font(.label, 11, .bold)).foregroundColor(l.result.ok ? skin.ink.good : skin.ink.danger)
                }.buttonStyle(.plain)
            }
            Button { model.panel = model.panel == .problems ? nil : .problems } label: {
                Text("Problems \(model.problems.count)").font(skin.font(.label, 11)).opacity(skin.dim(model.problems.isEmpty ? 0.5 : 1))
            }.buttonStyle(.plain)
        }
    }

    private func runButton(_ kind: WorkbenchModel.RunKind, _ hint: String?) -> some View {
        NavButton(label: kind.label + (hint.map { " \($0)" } ?? ""), enabled: model.running == nil) { Task { await model.run(kind) } }
    }

    // MARK: Files

    private var fileTree: some View {
        let tree = FileTree.build(model.files)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(FileTree.rows(tree, expanded: expanded), id: \.node.path) { row in
                    let n = row.node
                    Button {
                        if n.isDirectory { if expanded.contains(n.path) { expanded.remove(n.path) } else { expanded.insert(n.path) } } else { model.open(n.path) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: n.isDirectory ? (expanded.contains(n.path) ? "chevron.down" : "chevron.right") : "doc.text")
                                .font(.system(size: 9)).frame(width: 12).opacity(0.6)
                            Text(n.name).font(skin.font(.code, 12, n.path == model.openPath ? .bold : .regular)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 8 + CGFloat(row.depth) * 12).padding(.vertical, 3).padding(.trailing, 6)
                        .background(n.path == model.openPath ? skin.ink.primary.opacity(0.15) : .clear)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .background(skin.ink.shade.opacity(0.2))
        .onChange(of: model.openPath) { _, p in expanded.formUnion(FileTree.parents(of: p)) }
        .onChange(of: model.files) { _, f in expanded.formUnion(FileTree.build(f).filter(\.isDirectory).map(\.path)) }
    }

    // MARK: Below the editor

    @ViewBuilder private var hoverStrip: some View {
        if let h = model.hover, !h.isEmpty {
            Divider().overlay(skin.ink.ink.opacity(0.1))
            Text(h).font(skin.font(.code, 11)).lineLimit(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
                .background(skin.ink.shade.opacity(0.25))
        }
    }

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                tab("Output", .output)
                tab("Problems \(model.problems.count)", .problems)
                Spacer()
                Button { model.panel = nil } label: { Image(systemName: "xmark").font(.system(size: 10)) }.buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            ScrollView {
                Group {
                    if model.panel == .problems { problemList } else { output }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .background(skin.ink.shade.opacity(0.25))
    }

    private func tab(_ label: String, _ p: WorkbenchModel.Panel) -> some View {
        Button { model.panel = p } label: { Text(label).font(skin.font(.label, 11, model.panel == p ? .heavy : .regular)) }.buttonStyle(.plain)
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let l = model.last {
                Text("\(l.result.ok ? "✓" : "✕") \(l.kind.label) · \(String(format: "%.1fs", l.result.secs))" + (l.result.firstError.map { " · \($0.components(separatedBy: "\n")[0])" } ?? ""))
                    .font(skin.font(.label, 11, .bold)).foregroundColor(l.result.ok ? skin.ink.good : skin.ink.danger)
                Text(l.result.output).font(skin.font(.code, 11)).textSelection(.enabled)
            } else {
                Text("Nothing run yet.").font(skin.font(.label, 11)).opacity(skin.dim(0.6))
            }
        }
    }

    private var problemList: some View {
        VStack(alignment: .leading, spacing: 3) {
            if model.problems.isEmpty { Text("No problems.").font(skin.font(.label, 11)).opacity(skin.dim(0.6)) }
            ForEach(model.problems) { p in
                Button { model.jump(to: p.path, line: p.diagnostic.line, character: p.diagnostic.character) } label: {
                    Text(p.text).font(skin.font(.code, 11)).foregroundColor(p.diagnostic.severity == 1 ? skin.ink.danger : skin.ink.warn).lineLimit(2)
                }.buttonStyle(.plain)
            }
        }
    }
}

/// Under the editor: the mode, the command line or the last notice on the left, and the keys that fit now on the right.
struct VimBar: View {
    let vim: Vim
    @Environment(\.skin) private var skin

    var body: some View {
        HStack(spacing: 12) {
            Text(vim.status.isEmpty ? " " : vim.status).font(skin.font(.code, 11, .bold))
                .foregroundColor(vim.message == nil ? skin.ink.primary : skin.ink.warn).lineLimit(1)
            if !vim.pending.isEmpty { Text(vim.pending).font(skin.font(.code, 11, .bold)).foregroundColor(skin.ink.ink) }
            Spacer(minLength: 12)
            // A notice needs the room; the hints come back with the next key.
            HStack(spacing: 10) {
                ForEach(Array((vim.message == nil ? vim.hints : []).enumerated()), id: \.offset) { _, h in
                    HStack(spacing: 4) {
                        Text(h.key).font(skin.font(.code, 11, .bold)).foregroundColor(skin.ink.ink)
                        Text(h.label).font(skin.font(.label, 11)).foregroundColor(skin.ink.muted)
                    }
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(skin.ink.shade.opacity(0.25))
    }
}
