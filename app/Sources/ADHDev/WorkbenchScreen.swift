import ADHDevCore
import SwiftUI

/// The workbench of one ticket as Plan · Code · Review: a top bar (ticket chip, mode pill, tools), a role band, and below
/// them Shape (Plan) or the one centred editor (Code, Review). The files and the ladder are tools that float over the
/// margins and never push the editor.
struct WorkbenchScreen: View {
    let ticket: String?
    @Environment(\.skin) private var skin
    @Environment(Navigator.self) private var nav
    @Environment(FightStore.self) private var fights
    @Environment(WorkspaceStore.self) private var ws
    @State private var model = WorkbenchModel()
    @State private var ladder = LadderModel()
    @State private var tree = TreeModel()
    @State private var key = ""
    /// The mode whose editor state is live, so a switch saves the right one.
    @State private var shownMode: WorkMode = .code

    var body: some View {
        Group {
            if let ticket { workbench(ticket) } else { picker }
        }
        .task(id: ticket) {
            guard let ticket else { return }
            ws.enter(ticket)
            shownMode = ws.mode(ticket)
            await model.load(ticket: ticket)
            if let t = model.title { ws.remember(title: t, of: ticket) }
            restore(ticket, shownMode)
            ladder.onTick = { [model] in model.reloadFromDisk() }
            await ladder.load(ticket: ticket)
            #if DEBUG
            applyDebug(ticket)
            #endif
        }
        .onChange(of: ticket.map { ws.mode($0) }) { _, new in
            guard let ticket, let new, new != shownMode else { return }
            capture(ticket, shownMode)
            shownMode = new
            restore(ticket, new)
        }
        .onChange(of: ws.switcher != nil) { _, open in
            // The HUD previews where each ticket was left, this one included.
            if open, let ticket { capture(ticket, shownMode) }
        }
        .onDisappear {
            if let ticket { capture(ticket, shownMode); ws.leave(ticket) }
            model.stop(); ladder.stop()
        }
    }

    /// Saves where the editor is for a ticket's mode; Plan has no editor.
    private func capture(_ ticket: String, _ mode: WorkMode) {
        guard mode != .plan, model.ticket == ticket, let place = model.place else { return }
        ws.save(place, ticket: ticket, mode: mode)
    }

    /// Puts the editor back where the ticket's mode was left. A mode with no place yet keeps the file that is open.
    private func restore(_ ticket: String, _ mode: WorkMode) {
        guard mode != .plan, let s = ws.workspace.restore(ticket: ticket, mode: mode, files: model.files) else { return }
        model.restore(s)
    }

    #if DEBUG
    private func applyDebug(_ ticket: String) {
        let env = ProcessInfo.processInfo.environment
        if let m = env["ADHDEV_WB_VIEW"], let mode = WorkMode.allCases.first(where: { $0.label.lowercased() == m }) { ws.setMode(mode, for: ticket) }
        if env["ADHDEV_WB_LADDER"] == "1" { ws.ladderShown = true }
        if env["ADHDEV_WB_TREE"] == "1" { ws.treeShown = true }
        ladder.applyDebug(env, wb: model, shape: ws.shape(for: ticket), fights: fights, workspace: ws)
    }
    #endif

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
        let mode = ws.mode(ticket)
        return VStack(spacing: 0) {
            topBar(ticket, mode)
            Rectangle().fill(WorkChrome.roleColor(mode, skin)).frame(height: Tuning.Shell.roleBand)
            if let e = model.error { Text(e).font(skin.font(.label, 11)).foregroundColor(skin.ink.danger).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
            ZStack {
                switch mode {
                case .plan:
                    ShapeView(shape: ws.shape(for: ticket), project: model.project ?? model.repoName, repo: model.repoName) { ws.setMode(.code, for: ticket) }
                case .code, .review:
                    editorColumn
                }
            }
            .overlay(alignment: .leading) { if tree.visible { tool(TreeOverlay(tree: tree, wb: model, ladder: ladder), edge: .trailing) } }
            .overlay(alignment: .trailing) {
                if ws.ladderShown {
                    tool(LadderColumn(ladder: ladder, wb: model, shape: ws.shape(for: ticket),
                                      toPlan: { ws.setMode(.plan, for: ticket) }, toCode: { if mode == .plan { ws.setMode(.code, for: ticket) } })
                        .frame(width: Tuning.Shell.ladderWidth), edge: .leading)
                }
            }
        }
        .background { shortcuts }
        .onChange(of: model.files, initial: true) { _, f in tree.sync(files: f) }
        .onChange(of: mode, initial: true) { _, m in tree.pinned = m == .review }
        .onChange(of: ws.treeShown) { _, shown in if shown { tree.show(wb: model) } else { tree.leave(wb: model) } }
        .onChange(of: tree.focused) { _, f in nav.treeKeys = f }
        .onAppear { tree.ws = ws }
        .onDisappear { nav.treeKeys = false }
    }

    /// A tool panel: opaque, with a hairline on the side facing the editor, floating over the margin.
    private func tool<V: View>(_ content: V, edge: Edge.Set) -> some View {
        content
            .background(skin.ink.bg)
            .overlay(alignment: edge == .leading ? .leading : .trailing) { Rectangle().fill(skin.ink.ink.opacity(0.12)).frame(width: 1) }
            .shadow(color: skin.ink.ink.opacity(0.12), radius: 12, x: edge == .leading ? -4 : 4)
            .transition(.move(edge: edge == .leading ? .trailing : .leading).combined(with: .opacity))
    }

    /// The editor header, the editor in its centred column (or the route canvas), the hover strip and the bottom panel.
    private var editorColumn: some View {
        VStack(spacing: 0) {
            editorHeader
            Divider().overlay(skin.ink.ink.opacity(0.1))
            if ladder.center == .route {
                // The route canvas is not the editor: it makes room for the ladder instead of sitting under it.
                UnitRouteView(ladder: ladder).padding(.trailing, ws.ladderShown ? Tuning.Shell.ladderWidth : 0)
            } else {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    CodeEditor(model: model, skin: skin).frame(maxWidth: Tuning.Shell.editorWidth)
                    Spacer(minLength: 0)
                }
                hoverStrip
                if model.panel != nil { Divider().overlay(skin.ink.ink.opacity(0.1)); bottomPanel.frame(height: 190) }
            }
        }
    }

    /// Hidden buttons carry ⌘S, ⌘R and ⌘B (keyboardShortcut only fires on a real Button, and works while the editor has focus);
    /// ⌘1–3, ⌘L and ⌘\\ are read by `ShellKeys`.
    private var shortcuts: some View {
        Group {
            Button("") { model.save() }.keyboardShortcut("s", modifiers: .command)
            Button("") { Task { if !ladder.automatic, ladder.current?.runnable == true { await ladder.runCurrent(in: model) } else { await model.run(.unit) } } }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { Task { await model.run(.check) } }.keyboardShortcut("b", modifiers: .command)
        }
        .opacity(0).allowsHitTesting(false)
    }

    // MARK: Top bar

    private func topBar(_ ticket: String, _ mode: WorkMode) -> some View {
        let color = WorkChrome.roleColor(mode, skin)
        return ZStack {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Text(mode.role).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(color)
                    Text(ticket).font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.primary)
                    if let t = model.title { Text(t).font(skin.font(.body, 12)).lineLimit(1) }
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(skin.ink.ink.opacity(0.05)).overlay(Capsule().stroke(color.opacity(0.7))))
                Text(model.repoName).font(skin.font(.label, 11)).opacity(skin.dim(0.5))
                Spacer()
                Chip(label: "Files ⌘\\", on: ws.treeShown, color: skin.ink.primary) { withAnimation(.easeOut(duration: 0.15)) { ws.treeShown.toggle() } }
                ladderChip
            }
            PillToggle(options: WorkMode.allCases.map { ($0, "\($0.label) ⌘\($0.rawValue + 1)") },
                       selection: Binding(get: { mode }, set: { ws.setMode($0, for: ticket) }))
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// The ladder tool's button, which also says how the ladder stands while it is closed.
    private var ladderChip: some View {
        let label: String = {
            if ladder.liveRun { return "Ladder ⟳ \(ladder.auto?.phase ?? "")" }
            guard let u = ladder.current else { return "Ladder ⌘L" }
            let word = u.status == .passing ? "green" : u.status == .failing || u.status == .stopped ? "red" : "todo"
            return "Ladder \(u.idx)/\(ladder.units.count) \(word) ⌘L"
        }()
        let color = ladder.current.map { $0.status == .passing ? skin.ink.good : $0.status == .failing || $0.status == .stopped ? skin.ink.danger : skin.ink.primary } ?? skin.ink.primary
        return Chip(label: label, on: ws.ladderShown, color: color) { withAnimation(.easeOut(duration: 0.15)) { ws.ladderShown.toggle() } }
    }

    // MARK: Editor header and toolbar

    private var editorHeader: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.openPath + (model.dirty ? " ●" : "")).font(skin.font(.code, 12, .semibold)).lineLimit(1)
                Text(model.languageState).font(skin.font(.label, 10)).opacity(skin.dim(0.6)).lineLimit(1)
            }
            Spacer(minLength: 8)
            toolbar
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: Tuning.Shell.editorWidth)
        .frame(maxWidth: .infinity)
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
