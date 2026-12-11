import ADHDevCore
import SwiftUI

/// The workbench's right column: the ladder, the Manual / Automatic switch, the bar, Done when, the card, and Ask
/// (manual) or the live run (automatic).
struct LadderColumn: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let ladder: LadderModel
    let wb: WorkbenchModel
    let shape: ShapeModel
    /// Plan and Code are the workbench's modes: Shape lives in the first, tests and the editor in the second.
    let toPlan: () -> Void
    let toCode: () -> Void

    var body: some View {
        @Bindable var ladder = ladder
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(skin.cased("Ladder")).font(skin.font(.label, 11, .heavy)).opacity(skin.dim(0.6))
                    Spacer()
                    Chip(label: "＋ Shape", on: false, color: skin.ink.primary) { toPlan() }
                }
                modeRow
                if let e = ladder.error { Text(e).font(skin.font(.label, 11)).foregroundColor(skin.ink.danger) }
                if ladder.automatic, let line = ladder.auto?.line, !line.isEmpty {
                    Text(line).font(skin.font(.label, 11)).foregroundColor(ladder.liveRun ? skin.ink.primary : skin.ink.ink).fixedSize(horizontal: false, vertical: true)
                }
                unitList
                if let u = ladder.current {
                    bar(u)
                    doneWhen(u)
                    if !u.card.isEmpty { card(u) }
                }
                if ladder.automatic { ClaudePanel(key: "auto:\(ladder.ticket)", title: "Automatic run", fightButtons: false) } else { ask }
            }
            .padding(12)
        }
        .background(skin.ink.shade.opacity(0.2))
    }

    // MARK: Mode

    private var modeRow: some View {
        @Bindable var ladder = ladder
        return VStack(alignment: .leading, spacing: 8) {
            PillToggle(options: [(false, "Manual"), (true, "Automatic")], selection: $ladder.automatic).disabled(ladder.liveRun)
            if ladder.automatic {
                HStack(spacing: 8) {
                    Chip(label: "Auto-play \(ladder.autoplay ? "✓" : "○")", on: ladder.autoplay, color: skin.ink.primary) { if !ladder.liveRun { ladder.autoplay.toggle() } }
                    if ladder.liveRun {
                        NavButton(label: "Stop") { Task { await ladder.stopRun() } }
                    } else {
                        NavButton(label: "Run", enabled: ladder.ready) { Task { await ladder.start(in: wb) } }
                    }
                    Chip(label: "Route ↗", on: ladder.center == .route, color: skin.ink.primary) { ladder.center = ladder.center == .route ? .editor : .route }
                }
            } else {
                NavButton(label: ladder.running ? "Running…" : "Run unit ⌘R", enabled: ladder.current?.runnable == true && !ladder.running) {
                    Task { await ladder.runCurrent(in: wb) }
                }
            }
        }
    }

    // MARK: Units

    private var unitList: some View {
        VStack(alignment: .leading, spacing: 2) {
            if ladder.units.isEmpty { Text("No units yet. ＋ Shape one, or add them with unit.add.").font(skin.font(.body, 11)).opacity(skin.dim(0.6)) }
            ForEach(ladder.units) { u in
                let current = u.id == ladder.current?.id
                Button { ladder.select(u, in: wb); if u.runnable, !ladder.liveRun { toCode() } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(u, current: current).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.title).font(skin.font(.body, 12, current ? .bold : .regular)).multilineTextAlignment(.leading)
                            if !u.runnable { Text("red test not written yet").font(skin.font(.label, 10)).opacity(skin.dim(0.5)) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .background(RoundedRectangle(cornerRadius: skin.r(6)).fill(current ? skin.ink.primary.opacity(0.14) : .clear))
                    .opacity(u.runnable || u.status == .passing ? 1 : skin.dim(0.6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    /// ✓ for green; a dot for the current unit (red when its last run failed); the number for the rest.
    @ViewBuilder private func marker(_ u: LadderUnit, current: Bool) -> some View {
        if u.status == .passing {
            Text("✓").font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.good)
        } else if current {
            Circle().fill(u.status == .failing || u.status == .stopped ? skin.ink.danger : skin.ink.primary).frame(width: 9, height: 9)
        } else {
            Text("\(u.idx)").font(skin.font(.label, 11)).opacity(skin.dim(0.6))
        }
    }

    // MARK: Bar, Done when, card

    private func bar(_ u: LadderUnit) -> some View {
        let (word, color, message): (String, Color, String) = switch u.status {
        case .passing: ("GREEN", skin.ink.good, u.greenMsg ?? "")
        case .failing, .stopped: ("RED", skin.ink.danger, u.redMsg ?? "")
        case .todo: ("NOT RUN", skin.ink.muted, "")
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(word).font(skin.font(.label, 13, .black)).foregroundColor(color)
                Spacer()
                if let s = u.secs { Text(String(format: "%.1fs", s)).font(skin.font(.label, 11)).opacity(skin.dim(0.6)) }
            }
            if u.runnable { Text(u.testName).font(skin.font(.code, 11, .semibold)) }
            if !message.isEmpty { Text(message).font(skin.font(.code, 11)).foregroundColor(color).textSelection(.enabled) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(color.opacity(0.12)).overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(color.opacity(0.5))))
        .glow(color.opacity(0.45), 10)
    }

    private func doneWhen(_ u: LadderUnit) -> some View {
        let items = doneItems(u)
        return VStack(alignment: .leading, spacing: 4) {
            Text(skin.cased("Done when")).font(skin.font(.label, 10, .heavy)).opacity(skin.dim(0.6))
            ForEach(Array(items.enumerated()), id: \.offset) { _, i in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(i.state.mark).font(skin.font(.label, 11, .heavy))
                        .foregroundColor(i.state == .pass ? skin.ink.good : i.state == .fail ? skin.ink.danger : skin.ink.muted)
                    Text(i.label).font(skin.font(.body, 11)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if u.runnable {
                Button { jumpToTest(u) } label: { Text("open the test ↗").font(skin.font(.label, 11)).foregroundColor(skin.ink.primary) }.buttonStyle(.plain)
            }
        }
    }

    private func doneItems(_ u: LadderUnit) -> [DoneWhen.Item] {
        guard u.runnable else { return [] }
        let source = wb.openPath == u.testFile ? wb.text : (wb.root.flatMap { try? String(contentsOf: $0.appendingPathComponent(u.testFile), encoding: .utf8) } ?? "")
        let run: (ok: Bool, output: String)? =
            if let l = wb.last, l.kind == .unit, wb.lastTest == u.testName { (l.result.ok, l.result.output) }
            else if u.status == .passing { (true, "") }
            else if u.status != .todo, let m = u.redMsg { (false, m) }
            else { nil }
        return DoneWhen.items(source: source, test: u.testName, testFile: u.testFile, run: run)
    }

    private func jumpToTest(_ u: LadderUnit) {
        wb.open(u.testFile)
        ladder.center = .editor
        toCode()
        if let line = wb.testLines.first(where: { $0.value == u.testName })?.key { wb.jump(to: u.testFile, line: line - 1, character: 0) }
    }

    private func card(_ u: LadderUnit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(skin.cased("Card")).font(skin.font(.label, 10, .heavy)).opacity(skin.dim(0.6))
            Text(u.card).font(skin.font(.body, 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.postit.opacity(0.18)))
    }

    // MARK: Ask

    private var ask: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(skin.cased("Ask")).font(skin.font(.label, 10, .heavy)).opacity(skin.dim(0.6))
            HStack(spacing: 6) {
                ForEach(Array(Ladder.helpLevels.enumerated()), id: \.offset) { i, h in
                    Chip(label: h.label, on: (ladder.current?.helpLevel ?? 0) > i, color: skin.ink.primary) { send(h.ask, level: i + 1) }
                }
            }
            ClaudePanel(key: ladder.ticket, title: "Tutor", fightButtons: false, outgoing: tutor)
        }
    }

    private func tutor(_ question: String) -> String {
        Ladder.tutorPrompt(question: question, unit: ladder.current, file: wb.openPath,
                           diagnostics: wb.diagnostics.map { "\(wb.openPath):\($0.line + 1) \($0.message)" },
                           runTail: wb.last.map { Ladder.tail($0.result.output) })
    }

    private func send(_ question: String, level: Int) {
        let key = ladder.ticket, text = tutor(question)
        Sound.relief()
        Task {
            if let u = ladder.current { await ladder.raiseHelp(u, to: level) }
            if fights.session(key)?.view?.state == SessionState.none { await fights.start(key, prompt: text, shown: question) } else { await fights.prompt(key, text, shown: question) }
        }
    }
}
