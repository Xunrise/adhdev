import ADHDevCore
import AppKit
import SwiftUI

/// The window root: the top bar (unit chip, mode pill), the role band, the unit in its mode, the hint bar, and the
/// ⌥Tab HUD over everything. A unit is a ticket, or No task (`NoTask.unit`): Plan is the board, Code and Review explore a repo.
struct Shell: View {
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store
    @Environment(WorkspaceStore.self) private var ws
    @Environment(SpotStore.self) private var spots

    var body: some View {
        let unit = ShellUnit.of(ws.active == NoTask.unit ? nil : ws.active, store: store)
        Group {
            // A fight fills the window, as it always has.
            if case .battle(let id) = nav.screen {
                BattleScreen(fightID: id)
                    .transition(.asymmetric(insertion: .scale(scale: 1.08).combined(with: .opacity), removal: .opacity))
            } else {
                VStack(spacing: 0) {
                    ShellTopBar(unit: unit)
                    Rectangle().fill(unit.role.color).frame(height: Skin.roleBandH)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .background(Skin.bg)
                    if let tree, tree.focused, ws.switcher == nil {
                        // The file tree has the keys.
                        HintBar(hints: TreeKeys.hints, status: "-- FILES --", prompt: tree.prompt.map { "/" + $0 })
                    } else if ws.active != nil, ws.mode != .plan, ws.switcher == nil, spots.cycle == nil {
                        // The editor's vim layer: mode, command line, notices, which-key.
                        HintBar(hints: ws.keys.hints, status: ws.keys.status, pending: ws.keys.pending, prompt: ws.keys.prompt, message: ws.keys.message)
                    } else {
                        HintBar(hints: hints)
                    }
                }
            }
        }
        .background(Skin.bg)
        .foregroundColor(Skin.ink)
        .overlay(LevelUpBanner())
        .overlay(RoundSummaryOverlay())
        .overlay(alignment: .bottom) { UndoToast().padding(.bottom, Skin.hintbarH + 12) }
        .overlay(KeysOverlay())
        .overlay(QuickPicker())
        .overlay { if ws.switcher != nil { SwitcherHUD() } }
        .overlay { if ws.repoPicker != nil { RepoPickerHUD() } }
        .overlay { if spots.cycle?.shown == true { SpotHUD() } }
        .sheet(isPresented: Bindable(nav).composing) { NewTaskSheet() }
        .ignoresSafeArea()
        .onAppear(perform: styleWindows)
    }

    @ViewBuilder private var content: some View {
        switch nav.screen {
        case .workbench(let ticket?): WorkbenchScreen(ticket: ticket).id(ticket)
        default: PlanBoard()
        }
    }

    /// The file tree of the unit on screen, when it can have the keys.
    private var tree: TreeModel? { ws.mode == .plan ? nil : ws.activeTree }

    /// The keys that do something here and now.
    private var hints: [(String, String)] {
        if ws.switcher != nil { return [("release ⌥", "switch"), ("Tab", "next"), ("⇧Tab", "back"), ("Esc", "stay")] }
        if let c = spots.cycle {
            return c.sticky ? [("j k", "pick"), ("↵", "jump"), ("p", "pin"), ("Esc", "stay")]
                : [("release ⌃", "jump"), ("Tab", "next"), ("⇧Tab", "back"), ("p", "pin"), ("Esc", "stay")]
        }
        guard ws.active != nil else {
            return [("⌥Tab", "open units"), ("o", "new task"), ("j k ⏎", "move, open"), ("⌘K", "anything"), ("?", "all keys")]
        }
        if ws.mode == .plan { return [("⌘↵", "start now"), ("⌥Tab", "switch unit"), ("⌘2", "Code")] }
        return [("⌘1–3", "modes"), ("⌥Tab", "units"), ("⌘\\", "files"), ("⌘L", "ladder"), ("⌘S", "save"),
                ("⌘R", "run unit"), ("⌘B", "check"), ("⌘K", "anything")]
    }

    /// The top bar is the title bar: no title, transparent, the content under it.
    private func styleWindows() {
        DispatchQueue.main.async {
            for w in NSApp.windows {
                w.titlebarAppearsTransparent = true
                w.titleVisibility = .hidden
                w.styleMask.insert(.fullSizeContentView)
                w.backgroundColor = NSColor(Skin.bar)
            }
        }
    }
}

// MARK: The unit

/// What the shell says about the unit on screen: where it comes from, your role on it, its key and title.
struct ShellUnit {
    enum Source {
        case jira, pr, task, none
        var badge: String { switch self { case .jira: "Jira"; case .pr: "PR"; case .task: "Task"; case .none: "No task" } }
        var color: Color { switch self { case .jira: Skin.jira; case .pr: Skin.purple; case .task: Skin.amber; case .none: Skin.dim } }
        /// A board item's source: Jira, GitHub (a pull request or issue), or a task of your own.
        init(item: String) { self = item == "jira" ? .jira : item == "github" ? .pr : .task }
    }

    enum Role: String {
        case implementing, planned, exploring
        var color: Color { switch self { case .implementing: Skin.green; case .planned: Skin.amber; case .exploring: Skin.dim } }
        var label: String { rawValue.capitalized }
    }

    let key: String
    let title: String
    let source: Source
    let role: Role

    /// A ticket from the board: Jira when a Jira item links to it, a pull request when a GitHub item does; implementing
    /// while it is in progress.
    @MainActor static func of(_ ticket: String?, store: BoardStore) -> ShellUnit {
        guard let ticket else { return ShellUnit(key: "", title: "No task", source: .none, role: .exploring) }
        let item = store.entries["adhd:" + ticket]?.item
        let linked = store.entries.values.filter { $0.item.ticket == ticket }.map(\.item.source)
        return ShellUnit(key: ticket, title: item?.title ?? ticket, source: linked.contains("jira") ? .jira : linked.contains("github") ? .pr : .task,
                         role: item?.status == .doing ? .implementing : .planned)
    }
}

// MARK: Top bar

struct ShellTopBar: View {
    let unit: ShellUnit
    @Environment(Navigator.self) private var nav

    var body: some View {
        // Chip, pill, ⌘K: the two sides share what the pill leaves, so a long title truncates instead of covering it.
        HStack(spacing: 16) {
            HStack(spacing: 16) {
                Color.clear.frame(width: 62)  // traffic lights
                UnitChip(unit: unit)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ModePill()
            Button { nav.picking = true } label: {
                HStack(spacing: 6) { Kbd("⌘K"); Text("anything") }.font(Skin.caption).foregroundStyle(Skin.dim)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: Skin.topbarH)
        .background(Skin.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Skin.line).frame(height: 1) }
    }
}

struct SourceBadge: View {
    let source: ShellUnit.Source
    var body: some View {
        Text(source.badge).font(Skin.sans(10, .bold)).tracking(0.4).foregroundStyle(source.color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: Skin.radiusXs).stroke(source.color, lineWidth: 1))
    }
}

/// The unit chip is a button: it opens the repo picker. In Code and Review it names the repo the unit works in.
struct UnitChip: View {
    let unit: ShellUnit
    @Environment(WorkspaceStore.self) private var ws
    var body: some View {
        Button { ws.openRepoPicker() } label: { chip }.buttonStyle(.plain)
    }

    private var chip: some View {
        HStack(spacing: 7) {
            SourceBadge(source: unit.source)
            Text(unit.role.rawValue).font(Skin.caption).foregroundStyle(unit.role.color)
            if unit.source != .none {
                Text("\(unit.key) · \(unit.title)").font(Skin.ui).foregroundStyle(Skin.ink).lineLimit(1)
            }
            if ws.mode != .plan, let root = ws.roots[ws.active ?? NoTask.unit] {
                Text(root.lastPathComponent).font(Skin.mono(10.5)).foregroundStyle(Skin.dim).lineLimit(1)
            }
        }
        .padding(.leading, 4).padding(.trailing, 9).padding(.vertical, 2)
        .background(Skin.chipFill, in: RoundedRectangle(cornerRadius: Skin.radiusXl))
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusXl).stroke(unit.role.color, lineWidth: 1))
    }
}

/// Always `ws.mode` of the unit on screen, read here so a change from ⌘1–3, ␣p ␣c ␣r, the pill or a unit switch redraws it.
struct ModePill: View {
    @Environment(WorkspaceStore.self) private var ws
    var body: some View {
        let current = ws.mode
        HStack(spacing: 2) {
            ForEach(WorkMode.allCases, id: \.self) { m in
                Button { ws.pick(m) } label: {
                    Text(m.label).font(Skin.caption).foregroundStyle(m == current ? Skin.blue : Skin.dim)
                        .padding(.horizontal, 12).padding(.vertical, 3)
                        .background(m == current ? Skin.selection : .clear, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusXl).stroke(Skin.line, lineWidth: 1))
    }
}

// MARK: Hint bar

struct Kbd: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(key).font(Skin.mono(10.5)).foregroundStyle(Skin.ink).padding(.horizontal, 5)
            .overlay(RoundedRectangle(cornerRadius: Skin.radiusXs).stroke(Skin.lineStrong, lineWidth: 1))
    }
}

struct HintBar: View {
    let hints: [(String, String)]
    /// The editor's vim layer: its mode, the command line being typed, a notice, and the keys typed and waiting.
    var status: String?
    var pending = ""
    var prompt: String?
    var message: String?

    var body: some View {
        HStack(spacing: 18) {
            if let status, prompt == nil { Text(status).font(Skin.mono(11, .semibold)).foregroundStyle(Skin.blue) }
            if let prompt {
                // The command line, as in vim.
                HStack(spacing: 0) {
                    Text(prompt).font(Skin.mono(12)).foregroundStyle(Skin.ink)
                    Rectangle().fill(Skin.blue).frame(width: 7, height: 14)
                }
                Text(prompt.hasPrefix(":") ? ":w  :wa  :q  :wq  :q!  :e!  or a line number" : prompt.hasPrefix("/") ? "↵ search · Esc cancel" : "↵ apply · Esc cancel").foregroundStyle(Skin.faint)
            } else if let message {
                Text(message).font(Skin.mono(11.5)).foregroundStyle(message.hasPrefix("E") ? Skin.red : Skin.soft)
            } else {
                if pending == "␣" { Text("␣").font(Skin.mono(12)).foregroundStyle(Skin.blue) }
                ForEach(hints, id: \.0) { k, verb in HStack(spacing: 6) { Kbd(k); Text(verb) } }
            }
            Spacer()
            // showcmd: the count or prefix typed so far.
            if !pending.isEmpty, pending != "␣" { Text(pending).font(Skin.mono(12)).foregroundStyle(Skin.blue) }
        }
        .font(Skin.sans(11)).foregroundStyle(Skin.dim)
        .padding(.horizontal, 16)
        .frame(height: Skin.hintbarH)
        .background(Skin.bar)
        .overlay(alignment: .top) { Rectangle().fill(Skin.line).frame(height: 1) }
    }
}

// MARK: Code rows

/// One line of code as the shell draws it outside the editor (the switcher's previews): an 18 pt marker column, the
/// line number right-aligned in 34 pt, then the code.
struct CodeRow: View {
    let number: Int
    let text: AttributedString
    let focused: Bool
    var font = Skin.code

    var body: some View {
        HStack(spacing: 0) {
            Text(focused ? "▌" : " ").font(Skin.sans(10)).foregroundStyle(Skin.blue).frame(width: 18)
            Text("\(number)").font(font).foregroundStyle(Skin.faint).frame(width: 34, alignment: .trailing).padding(.trailing, 14)
            Text(text).font(font).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: Skin.codeLineH)
    }

    /// The lines of a file, coloured by `Skin.token`.
    static func highlight(_ text: String, path: String) -> [AttributedString] {
        let ns = text as NSString
        let starts = TextLines.starts(text)
        var lines = starts.indices.map { i -> AttributedString in
            let end = i + 1 < starts.count ? starts[i + 1] - 1 : ns.length
            var a = AttributedString(ns.substring(with: NSRange(location: starts[i], length: max(0, end - starts[i]))))
            a.foregroundColor = Skin.ink
            return a
        }
        for h in Syntax.highlights(text, path: path) {
            var line = TextLines.line(containing: h.range.location, starts: starts)
            while line < lines.count, starts[line] < NSMaxRange(h.range) {
                let lineEnd = line + 1 < starts.count ? starts[line + 1] - 1 : ns.length
                let from = max(h.range.location, starts[line]), to = min(NSMaxRange(h.range), lineEnd)
                if to > from, let r = Range(NSRange(location: from - starts[line], length: to - from), in: lines[line]) {
                    lines[line][r].foregroundColor = Skin.token(h.kind)
                }
                line += 1
            }
        }
        return lines
    }
}

// MARK: Repo picker

/// ␣o or the unit chip: the repo the unit on screen works in, over the automatic one. ⏎ picks, Esc stays.
struct RepoPickerHUD: View {
    @Environment(WorkspaceStore.self) private var ws

    var body: some View {
        ZStack {
            Skin.scrim
            if let p = ws.repoPicker {
                let current = ws.repoChoice[ws.active ?? NoTask.unit]
                VStack(alignment: .leading, spacing: 12) {
                    Text("Work in").font(Skin.heading).foregroundStyle(Skin.ink)
                    // A window of rows around the selection: the daemon can know dozens of repos.
                    let rows = Tuning.Shell.repoRows, from = max(0, min(p.index - rows / 2, p.items.count - rows))
                    VStack(spacing: 2) {
                        ForEach(Array(p.items.enumerated()).filter { $0.offset >= from && $0.offset < from + rows }, id: \.offset) { i, item in
                            row(item, selected: i == p.index, chosen: item.choice == current && item != .folder)
                        }
                    }
                    HStack(spacing: 18) {
                        HStack(spacing: 6) { Kbd("j k"); Text("move") }
                        HStack(spacing: 6) { Kbd("⏎"); Text("pick") }
                        HStack(spacing: 6) { Kbd("Esc"); Text("stay") }
                    }
                    .font(Skin.sans(11)).foregroundStyle(Skin.dim)
                }
                .padding(Tuning.Shell.switcherPad)
                .frame(width: Skin.editorW)
                .background { RoundedRectangle(cornerRadius: Skin.radiusHud).fill(Skin.hud).shadow(color: Skin.shadow.opacity(0.6), radius: 40, y: 30) }
                .overlay(RoundedRectangle(cornerRadius: Skin.radiusHud).stroke(Skin.hairline, lineWidth: 1))
            }
        }
    }

    private func row(_ item: RepoPicker.Item, selected: Bool, chosen: Bool) -> some View {
        HStack(spacing: 10) {
            switch item {
            case .automatic:
                Text("Automatic").font(Skin.ui).foregroundStyle(Skin.ink)
                Text("the ticket's project, else the latest one").font(Skin.caption).foregroundStyle(Skin.dim)
            case .project(let name, let repo, let path):
                Text(name).font(Skin.ui).foregroundStyle(Skin.ink)
                Text(repo == name ? path : "\(repo) · \(path)").font(Skin.mono(10.5)).foregroundStyle(Skin.dim).lineLimit(1).truncationMode(.head)
            case .folder:
                Text("Choose folder…").font(Skin.ui).foregroundStyle(Skin.blue)
            }
            Spacer(minLength: 8)
            if chosen || (item == .automatic && ws.repoChoice[ws.active ?? NoTask.unit] == nil) { Text("●").font(Skin.micro).foregroundStyle(Skin.blue) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(selected ? Skin.tileSelected : .clear, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(selected ? Skin.ink.opacity(0.85) : .clear, lineWidth: 2))
    }
}

// MARK: ⌥Tab switcher

/// The ⌥Tab HUD: one tile per ticket, most recent first, each previewing where it was left; when the tiles do not fit the
/// window it is a list, one row per unit. Letting go of ⌥ switches.
struct SwitcherHUD: View {
    @Environment(WorkspaceStore.self) private var ws
    @Environment(BoardStore.self) private var store

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Skin.scrim
                if let s = ws.switcher {
                    let tiles = Switcher.tilesFit(count: s.items.count, width: geo.size.width)
                    VStack(alignment: .leading, spacing: 14) {
                        if tiles {
                            HStack(alignment: .top, spacing: Tuning.Shell.switcherGap) {
                                ForEach(Array(s.items.enumerated()), id: \.element) { i, key in
                                    SwitcherTile(key: key, unit: ShellUnit.of(key == NoTask.unit ? nil : key, store: store), selected: i == s.index, current: key == ws.active)
                                }
                            }
                        } else {
                            VStack(spacing: 2) {
                                ForEach(Array(s.items.enumerated()), id: \.element) { i, key in
                                    SwitcherRow(key: key, unit: ShellUnit.of(key == NoTask.unit ? nil : key, store: store), selected: i == s.index, current: key == ws.active)
                                }
                            }
                            .frame(maxWidth: Skin.editorW)
                        }
                        keyLegend
                    }
                    .padding(Tuning.Shell.switcherPad)
                    .background(Skin.hud, in: RoundedRectangle(cornerRadius: Skin.radiusHud))
                    .overlay(RoundedRectangle(cornerRadius: Skin.radiusHud).stroke(Skin.hairline, lineWidth: 1))
                    .shadow(color: Skin.shadow.opacity(0.6), radius: 40, y: 30)
                }
            }
        }
    }

    private var keyLegend: some View {
        HStack(spacing: 18) {
            HStack(spacing: 6) { Text("release"); Kbd("⌥"); Text("to switch") }
            HStack(spacing: 6) { Kbd("⌥Tab"); Text("flick to the last unit") }
            HStack(spacing: 6) { Kbd("⌘1–3"); Text("modes inside a unit") }
            HStack(spacing: 6) { Kbd("Esc"); Text("stay") }
        }
        .font(Skin.sans(11)).foregroundStyle(Skin.dim)
    }
}

/// A unit as one row of the list switcher: its badge, key, title and where it was left.
struct SwitcherRow: View {
    let key: String
    let unit: ShellUnit
    let selected: Bool
    let current: Bool
    @Environment(WorkspaceStore.self) private var ws

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(unit.role.color).frame(width: 3, height: 26)
            SourceBadge(source: unit.source)
            if unit.source != .none { Text(unit.key).font(Skin.mono(10.5)).foregroundStyle(Skin.dim) }
            Text(unit.title).font(Skin.heading).foregroundStyle(Skin.ink).lineLimit(1)
            Spacer(minLength: 12)
            Text(current ? "here now" : ws.workspace.lastFocus(key)).font(Skin.caption).foregroundStyle(Skin.soft).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(selected ? Skin.tileSelected : .clear, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(selected ? Skin.ink.opacity(0.85) : .clear, lineWidth: 2))
        .opacity(selected ? 1 : 0.85)
    }
}

struct SwitcherTile: View {
    let key: String
    let unit: ShellUnit
    let selected: Bool
    let current: Bool
    @Environment(WorkspaceStore.self) private var ws

    var body: some View {
        let mode = ws.mode(key)
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(unit.role.color).frame(height: 3)
            preview(mode)
            HStack(spacing: 7) {
                SourceBadge(source: unit.source)
                Text(unit.key).font(Skin.mono(10.5)).foregroundStyle(Skin.dim)
                Text(unit.role.rawValue).font(Skin.micro).foregroundStyle(unit.role.color)
            }
            Text(unit.title).font(Skin.heading).foregroundStyle(Skin.ink).lineLimit(1)
            Text(ws.workspace.lastFocus(key)).font(Skin.caption).foregroundStyle(Skin.soft).lineLimit(1)
            HStack(spacing: 9) {
                ForEach(WorkMode.allCases, id: \.self) { m in
                    let on = ws.workspace.visitedModes(key).contains(m)
                    Text("\(on ? "●" : "○") \(m.label)").font(Skin.sans(10.5, m == mode ? .bold : .regular))
                        .foregroundStyle(m == mode ? Skin.ink : on ? Skin.soft : Skin.ghost)
                }
                Spacer()
                Text(current ? "here now" : ago(ws.workspace.lastSeen(key))).font(Skin.micro).foregroundStyle(Skin.dim)
            }
        }
        .padding(10)
        .frame(width: selected ? Tuning.Shell.switcherTileSelected : Tuning.Shell.switcherTile)
        .background(selected ? Skin.tileSelected : .clear, in: RoundedRectangle(cornerRadius: Skin.radius2xl))
        .overlay(RoundedRectangle(cornerRadius: Skin.radius2xl).stroke(selected ? Skin.ink.opacity(0.85) : .clear, lineWidth: 2))
        .opacity(selected ? 1 : 0.85)
    }

    /// The last thing focused in the ticket's mode: the lines around its caret line.
    private func preview(_ mode: WorkMode) -> some View {
        Group {
            if mode != .plan, let s = ws.workspace.state(ticket: key, mode: mode), let root = ws.roots[key],
               let text = try? String(contentsOf: root.appendingPathComponent(s.file), encoding: .utf8) {
                let lines = CodeRow.highlight(text, path: s.file)
                let from = max(0, min(s.line - 2, lines.count - 7))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(from..<min(from + 7, lines.count), id: \.self) { i in
                        CodeRow(number: i + 1, text: lines[i], focused: i == s.line, font: Skin.codeSm)
                            .background(i == s.line ? Skin.selection : .clear)
                    }
                }
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Text(unit.title).font(Skin.heading).foregroundStyle(Skin.soft).padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(height: 150)
        .background(Skin.bg, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Skin.lineStrong, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private func ago(_ d: Date?) -> String {
        guard let d else { return "not opened yet" }
        let m = Int(-d.timeIntervalSinceNow / 60)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : "\(m / 60) h ago"
    }
}
