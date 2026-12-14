import ADHDevCore
import SwiftUI

/// One ticket in its mode, under the shell's top bar: Plan (shaping and the ticket's card), or the one centred editor
/// (Code, Review) with the minimap slot on its right. The files and the ladder are tools that float over the margins
/// and never push the editor.
struct WorkbenchScreen: View {
    let ticket: String
    @Environment(Navigator.self) private var nav
    @Environment(FightStore.self) private var fights
    @Environment(WorkspaceStore.self) private var ws
    @Environment(SpotStore.self) private var spots
    @Environment(BoardStore.self) private var store
    @State private var model = WorkbenchModel()
    @State private var ladder = LadderModel()
    @State private var review = ReviewCase()
    /// The mode whose editor state is live, so a switch saves the right one.
    @State private var shownMode: WorkMode = .code

    private static let ladderW: CGFloat = 340
    private static let headerH: CGFloat = 30

    var body: some View {
        let mode = ws.mode(ticket)
        let tree = ws.tree(for: ticket)
        VStack(spacing: 0) {
            if let e = model.error { Text(e).font(Skin.caption).foregroundStyle(Skin.red).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
            ZStack {
                if mode == .plan {
                    PlanTaskView(ticket: ticket, model: model, ladder: ladder, shape: ws.shape(for: ticket)) { startCode(at: $0) }
                } else if model.noRepo {
                    Text("No project has a repo yet, so there is nothing to explore. Give a project a repo and it shows up here.")
                        .font(Skin.ui).foregroundStyle(Skin.dim).multilineTextAlignment(.center)
                        .frame(width: Skin.editorW).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if mode == .review {
                    reviewArea
                } else {
                    editorArea
                }
            }
            // Over the left margin: the editor keeps its place.
            .overlay(alignment: .leading) { if mode == .code, tree.shown(in: mode) { TreePanel(tree: tree) } }
            // References and symbols, over the same margin.
            .overlay(alignment: .leading) { if mode == .code { IntelListPanel(intel: model.intel) } }
            .overlay(alignment: .trailing) {
                if ws.ladderShown {
                    tool(LadderColumn(ladder: ladder, wb: model, shape: ws.shape(for: ticket),
                                      toPlan: { ws.setMode(.plan, for: ticket) }, toCode: { if mode == .plan { ws.setMode(.code, for: ticket) } })
                        .frame(width: Self.ladderW), edge: .leading)
                }
            }
        }
        .background { shortcuts(mode) }
        .task(id: ticket + "|" + (ws.repoChoice[ticket] ?? "")) {
            ws.enter(ticket)
            shownMode = ws.mode(ticket)
            ws.keys.bindPseudo()
            await model.load(ticket: ticket, recentProjects: store.recent.map(\.project), choice: ws.repoChoice[ticket])
            ws.keys.bindWish(model.wish.active ? model.wish : nil)
            ws.keys.bindLanguages(model)
            ws.keys.bindIntel(model)
            ws.keys.bindLanes(model)
            if let root = model.root { ws.remember(root: root, of: ticket) }
            tree.attach(model, ticket: model.ticket)
            tree.modeChanged(to: shownMode)
            restore(shownMode)
            // Spots start here, so the file `load` opened before the saved place came back is not remembered.
            spots.bind(ticket: ticket, here: { [model] in model.here }, go: { [model] in model.jump(to: $0.file, line: $0.line - 1, character: 0) })
            model.onLeave = { [spots] in spots.visit($0) }
            bindSpotKeys()
            tree.opened(model.openPath)
            ladder.onTick = { [model] in model.reloadFromDisk() }
            // No task has no ladder: it is no ticket's unit of work.
            if ticket != NoTask.unit { await ladder.load(ticket: ticket) }
            #if DEBUG
            applyDebug()
            #endif
        }
        // Review opens the ticket's Waypoint case and feeds it the notes and where Code walked.
        .task(id: "\(ticket)|\(mode == .review)|\(model.root?.path ?? "")") {
            if mode == .review, model.root != nil { await review.open(ticket: ticket, path: tree.codeVisits, root: model.root) }
        }
        .onChange(of: ws.mode(ticket)) { _, new in
            guard new != shownMode else { return }
            capture(shownMode)
            shownMode = new
            tree.dropPreview()
            tree.modeChanged(to: new)
            restore(new)
        }
        .onChange(of: model.openPath) { _, path in
            tree.opened(path)
            tree.visit(path: path, line: model.caretLine - 1, text: model.text)
        }
        .onChange(of: model.caretLine) { _, line in
            tree.visit(path: model.openPath, line: line - 1, text: model.text)
            model.lanes.caretMoved()
        }
        // Typing in a previewed file makes it the one you work in; saving changes its symbols.
        .onChange(of: model.dirty) { _, dirty in if dirty { tree.adoptPreview() } else { tree.refresh() } }
        .onChange(of: ws.switcher != nil) { _, open in
            // The HUD previews where each ticket was left, this one included.
            if open { capture(shownMode) }
        }
        .onChange(of: model.openPath) { _, _ in if let h = model.here { spots.visit(h) } }
        .onDisappear {
            capture(shownMode)
            tree.detach()
            ws.leave(ticket)
            model.stop(); ladder.stop(); spots.unbind(ticket)
        }
    }

    /// ␣s the panel (held open), ␣a pin or unpin the open file, ␣1–4 the pinned files, ⌃o the previous spot. The editor's
    /// leader tables list them in which-key (1–4 as one entry); ⌃Tab and ⌃1–4 are read by `SpotKeys`.
    private func bindSpotKeys() {
        let keys = ws.keys
        keys.bind("␣s", "spots") { [spots] _ in spots.openSticky() }
        keys.bind("␣a", "pin file") { [spots] _ in spots.togglePinHere() }
        for n in 1...Tuning.Spots.pins {
            keys.bind("␣\(n)", "pinned", whichKey: n == 1 ? .merged(key: "1–4", label: "pinned") : .hidden) { [spots] _ in spots.jump(slot: n - 1) }
        }
        keys.bind("⌃o", "back", hint: .init("⌃o", "back", order: 90)) { [spots] _ in spots.back() }
    }

    /// Saves where the editor is for the ticket's mode; Plan has no editor.
    private func capture(_ mode: WorkMode) {
        // While a file is previewed, the editor shows it: the place to save is the kept file's.
        guard mode != .plan, model.unit == ticket, let place = ws.tree(for: ticket).keptPlace ?? model.place else { return }
        ws.save(place, ticket: ticket, mode: mode)
    }

    /// Puts the editor back where the ticket's mode was left. A mode with no place yet keeps the file that is open.
    private func restore(_ mode: WorkMode) {
        guard mode != .plan, let s = ws.workspace.restore(ticket: ticket, mode: mode, files: model.files) else { return }
        model.restore(s)
    }

    /// Plan's "Start now" and "Start at": Code, at the file when one is given.
    private func startCode(at file: String?) {
        if let file { ws.save(WorkState(file: file), ticket: ticket, mode: .code) }
        ws.setMode(.code, for: ticket)
    }

    #if DEBUG
    /// `ADHDEV_WB_VIEW=<plan|code|review>`, `ADHDEV_WB_LADDER=1`, `ADHDEV_WB_TREE=1`, `ADHDEV_WB_PIN=<files>`, and the ladder's own hooks.
    private func applyDebug() {
        let env = ProcessInfo.processInfo.environment
        if let m = env["ADHDEV_WB_VIEW"], let mode = WorkMode.allCases.first(where: { $0.label.lowercased() == m }) { ws.setMode(mode, for: ticket) }
        if env["ADHDEV_WB_LADDER"] == "1" { ws.ladderShown = true }
        if env["ADHDEV_WB_TREE"] == "1" { ws.tree(for: ticket).isOpen = true }
        if let pins = env["ADHDEV_WB_WISH_PIN"] {
            let lines = pins.split(separator: ",").compactMap { Int($0) }
            Task { try? await Task.sleep(for: .seconds(4)); for l in lines { model.wishPin(line: l - 1) } }
        }
        for f in env["ADHDEV_WB_PIN"]?.split(separator: ",") ?? [] { spots.togglePin(String(f)) }
        ladder.applyDebug(env, wb: model, shape: ws.shape(for: ticket), fights: fights, workspace: ws)
    }
    #endif

    /// A tool panel: opaque, with a hairline on the side facing the editor, floating over the margin.
    private func tool<V: View>(_ content: V, edge: Edge.Set) -> some View {
        content
            .background(Skin.win)
            .overlay(alignment: edge == .leading ? .leading : .trailing) { Rectangle().fill(Skin.line).frame(width: 1) }
            .shadow(color: Skin.shadow.opacity(0.4), radius: 12, x: edge == .leading ? -4 : 4)
            .transition(.move(edge: edge == .leading ? .trailing : .leading).combined(with: .opacity))
    }

    /// Hidden buttons carry ⌘S, ⌘R, ⌘B and (in Plan) ⌘↵: keyboardShortcut only fires on a real Button, and works while
    /// the editor has focus. ⌘1–3, ⌘L and ⌘\\ are read by `ShellKeys`.
    private func shortcuts(_ mode: WorkMode) -> some View {
        Group {
            Button("") { model.save() }.keyboardShortcut("s", modifiers: .command)
            Button("") { Task { if !ladder.automatic, ladder.current?.runnable == true { await ladder.runCurrent(in: model) } else { await model.run(.unit) } } }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { Task { await model.run(.check) } }.keyboardShortcut("b", modifiers: .command)
            if mode == .plan { Button("") { startCode(at: nil) }.keyboardShortcut(.return, modifiers: .command) }
        }
        .opacity(0).allowsHitTesting(false)
    }

    // MARK: Review

    @ViewBuilder private var reviewArea: some View {
        switch review.state {
        case .ready(let url):
            ReviewCanvas(url: url) { openInCode($0, line: $1) }
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable(let why):
            Text("\(why)\nStart Waypoint, then open Review again.")
                .font(Skin.ui).foregroundStyle(Skin.dim).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A code source from the case: Code at that line, saved as Code's place so the switch restores it.
    private func openInCode(_ path: String, line: Int) {
        guard let root = model.root, let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else { return }
        let at = TextLines.offset(line: line - 1, character: 0, starts: TextLines.starts(text), length: text.utf16.count)
        ws.save(WorkState(file: path, scroll: Double(max(0, line - 5)) * Skin.codeLineH, cursor: at, line: line - 1), ticket: ticket, mode: .code)
        ws.setMode(.code, for: ticket)
    }

    // MARK: Editor

    /// The editor centred in its column, the minimap slot right of it, then the hover strip and the bottom panel.
    @ViewBuilder private var editorArea: some View {
        if ladder.center == .route {
            // The route canvas is not the editor: it makes room for the ladder instead of sitting under it.
            UnitRouteView(ladder: ladder).padding(.trailing, ws.ladderShown ? Self.ladderW : 0)
        } else {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    // The empty margin left of the editor holds wishlang's notes.
                    ZStack(alignment: .topTrailing) {
                        Color.clear
                        WishNotesView(model: model, top: Self.headerH)
                        LaneColumn(lanes: model.lanes, trailing: false).padding(.top, Self.headerH)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    VStack(spacing: 0) {
                        editorHeader
                        CodeEditor(model: model, keys: ws.keys)
                    }
                    .frame(width: Skin.editorW)
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        MinimapBar(model: model).frame(width: Skin.minimapW).padding(.top, Self.headerH)
                        LaneColumn(lanes: model.lanes, trailing: true).padding(.leading, Skin.minimapW).padding(.top, Self.headerH)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                LanguageOffer(model: model)
                hoverStrip
                if model.panel != nil { Rectangle().fill(Skin.line).frame(height: 1); bottomPanel.frame(height: 190) }
            }
        }
    }

    /// The file's path, then what the last run said and the problem count.
    private var editorHeader: some View {
        HStack(spacing: 10) {
            let previewing = ws.tree(for: ticket).browser.preview != nil
            Text(model.openPath).font(Skin.mono(11)).italic(previewing).foregroundStyle(previewing ? Skin.soft : Skin.dim).lineLimit(1)
            LanguageLabel(model: model)
            if previewing {
                Text("PREVIEW").font(Skin.micro).tracking(1).foregroundStyle(Skin.blue)
                    .padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: Skin.radiusXs).stroke(Skin.blue, lineWidth: 1))
                Text("↵ or click to keep it").font(Skin.caption).foregroundStyle(Skin.faint)
            }
            if model.dirty { Text("● unsaved · ⌘S").font(Skin.caption).foregroundStyle(Skin.faint) }
            Spacer()
            if let w = model.wishStatus {
                // wishlang: the running cycle, or the last one, and the view ␣w picked.
                HStack(spacing: 8) {
                    if let p = w.progress {
                        ProgressView().controlSize(.mini)
                        Text("cycle · \(p)").foregroundStyle(Skin.blue)
                    } else if let c = w.last {
                        Text("⚙ last cycle: \(c)").foregroundStyle(Skin.soft)
                    }
                    Text("· \(w.view)").foregroundStyle(Skin.faint)
                }
                .font(Skin.caption).lineLimit(1).frame(maxWidth: Tuning.Wish.statusW, alignment: .trailing)
            // The zoom, and where the pseudocode came from: Claude, its cache, or what it is waiting for.
            } else if !model.pseudoSource.isEmpty { Text("\(model.zoom.label) · \(model.pseudoSource)").font(Skin.caption).foregroundStyle(Skin.faint).lineLimit(1) }
            if model.showWho {
                HStack(spacing: 8) {
                    HStack(spacing: 3) { Rectangle().fill(Skin.blue).frame(width: 2, height: 10); Text("Claude") }
                    HStack(spacing: 3) { Rectangle().fill(Skin.green.opacity(Tuning.Marks.youOpacity)).frame(width: 2, height: 10); Text("you") }
                    if let source = model.provenance?.source { Text("· \(source)").foregroundStyle(Skin.faint) }
                }
                .font(Skin.caption).foregroundStyle(Skin.soft).lineLimit(1)
            }
            if let r = model.running {
                ProgressView().controlSize(.mini)
                Text("\(r.label)…").font(Skin.caption).foregroundStyle(Skin.blue)
            } else if let l = model.last {
                Button { model.panel = model.panel == .output ? nil : .output } label: {
                    Text("\(l.result.ok ? "✓" : "✕") \(l.kind.label) \(String(format: "%.1fs", l.result.secs))")
                        .font(Skin.caption).foregroundStyle(l.result.ok ? Skin.green : Skin.red)
                }.buttonStyle(.plain)
            }
            if !model.problems.isEmpty {
                Button { model.panel = model.panel == .problems ? nil : .problems } label: {
                    Text("\(model.problems.count) problems").font(Skin.caption).foregroundStyle(Skin.amber)
                }.buttonStyle(.plain)
            }
            SpotStrip()
        }
        .padding(.horizontal, 16).frame(height: Self.headerH)
    }

    // MARK: Below the editor

    @ViewBuilder private var hoverStrip: some View {
        if let h = model.hover, !h.isEmpty {
            Rectangle().fill(Skin.line).frame(height: 1)
            Text(h).font(Skin.mono(11)).foregroundStyle(Skin.soft).lineLimit(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
                .background(Skin.win)
        }
    }

    private var bottomPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                tab("Output", .output)
                tab("Problems \(model.problems.count)", .problems)
                Spacer()
                Button { model.panel = nil } label: { Image(systemName: "xmark").font(Skin.sans(10)) }.buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            ScrollView {
                Group {
                    if model.panel == .problems { problemList } else { output }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .background(Skin.win)
    }

    private func tab(_ label: String, _ p: WorkbenchModel.Panel) -> some View {
        Button { model.panel = p } label: {
            Text(label).font(Skin.sans(11, model.panel == p ? .semibold : .regular)).foregroundStyle(model.panel == p ? Skin.ink : Skin.dim)
        }.buttonStyle(.plain)
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let l = model.last {
                Text("\(l.result.ok ? "✓" : "✕") \(l.kind.label) · \(String(format: "%.1fs", l.result.secs))" + (l.result.firstError.map { " · \($0.components(separatedBy: "\n")[0])" } ?? ""))
                    .font(Skin.sans(11, .bold)).foregroundStyle(l.result.ok ? Skin.green : Skin.red)
                Text(l.result.output).font(Skin.mono(11)).foregroundStyle(Skin.soft).textSelection(.enabled)
            } else {
                Text("Nothing run yet.").font(Skin.sans(11)).foregroundStyle(Skin.dim)
            }
        }
    }

    private var problemList: some View {
        VStack(alignment: .leading, spacing: 3) {
            if model.problems.isEmpty { Text("No problems.").font(Skin.sans(11)).foregroundStyle(Skin.dim) }
            ForEach(model.problems) { p in
                Button { model.jump(to: p.path, line: p.diagnostic.line, character: p.diagnostic.character) } label: {
                    Text(p.text).font(Skin.mono(11)).foregroundStyle(p.diagnostic.severity == 1 ? Skin.red : Skin.amber).lineLimit(2)
                }.buttonStyle(.plain)
            }
        }
    }
}
