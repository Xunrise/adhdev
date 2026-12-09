import ADHDevCore
import SwiftUI

/// The ticket's Claude session in the task view: state, latest reply, recent tool calls, permission buttons,
/// a reply box, interrupt, and the way into a fight. An ended session that can be resumed shows as ended and
/// comes back on the first action (the daemon does it).
///
/// The quest giver in the prep screen reuses it: `begin` takes the first message when there is no session yet (it
/// starts one), and `fightButtons: false` hides the way into a fight.
struct ClaudePanel: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var board
    let key: String
    var title: String?
    /// The ticket, for its workflow gate; nil where there is none (the quest giver).
    var detail: TicketDetail?
    var fightButtons = true
    /// A change puts the cursor in the reply field.
    var focusTick = 0
    var begin: ((String) async -> Void)?
    /// Rewrites what the reply box sends (the workbench's Ask wraps each question in the tutor brief).
    var outgoing: ((String) -> String)?
    @State private var reply = ""
    @FocusState private var replyFocused: Bool

    var body: some View {
        // Read first so the panel redraws when the ticket enters or leaves a fight.
        let fight = fights.fight(of: key)
        Panel(verbatim: title ?? skin.cased("Claude")) {
            if let view = fights.session(key)?.view {
                session(view, inFight: fight != nil)
            } else {
                ProgressView().controlSize(.small)
            }
            if fightButtons { fightRow(fight) }
        }
        .watchSessions([key])
    }

    @ViewBuilder private func session(_ v: SessionView, inFight: Bool) -> some View {
        let state = v.state
        let look = BossLook.of(state)
        HStack(spacing: 10) {
            MiniBoss(key: key, state: state, phase: detail?.phase).frame(width: 34, height: 24)
            Text(skin.wording.state(state)).font(skin.font(.label, 12, .heavy)).textCase(skin.caps).foregroundColor(skin.tone(look.pill).text)
                .padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(skin.tone(look.pill).fill))
            if let s = v.status, state == .working { Text("⟳ " + s).font(skin.font(.label, 11)).foregroundColor(skin.ink.primary).lineLimit(1) }
            Spacer()
            if v.context != nil {
                Text("\(skin.wording.manaWord) \(BossBars.manaLabel(v.context))").font(skin.font(.label, 10)).opacity(skin.dim(0.5))
            }
        }
        if let e = v.error, !e.isEmpty { Text(e).font(skin.font(.body, 11)).foregroundColor(skin.ink.danger) }
        if let p = v.permission, state == .needs {
            VStack(alignment: .leading, spacing: 8) {
                Text("⚠ " + (p.title ?? "Permission needed")).font(skin.font(.body, 12, .semibold)).foregroundColor(skin.ink.danger)
                HStack(spacing: 6) {
                    ForEach(p.options, id: \.optionId) { o in
                        Chip(label: o.name, on: false, color: o.isAllow ? skin.ink.good : skin.ink.danger) {
                            if o.isAllow { Sound.relief() } else { Sound.release(0.5) }
                            Task { await fights.answer(key, o.optionId) }
                        }
                    }
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.danger.opacity(0.08)))
        }
        let spoken = Dialogue.spoken(v.segments)
        if !spoken.isEmpty || !(v.message ?? "").isEmpty {
            ScrollView {
                Text(spoken.isEmpty ? (v.message ?? "") : spoken).font(skin.font(.body, 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220).padding(10)
            .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.tone(look.pill).text.opacity(0.08)))
        }
        if !v.tools.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(v.tools.suffix(6), id: \.id) { t in
                    HStack(spacing: 6) {
                        Text(t.status == "completed" ? "✓" : t.status == "failed" ? "✗" : "…").foregroundColor(t.status == "failed" ? skin.ink.danger : skin.ink.good)
                        Text(t.title ?? t.kind ?? "").lineLimit(1)
                    }
                }
            }
            .font(skin.font(.label, 10.5)).foregroundColor(skin.ink.good.opacity(skin.dim(0.7)))
        }
        if let d = detail, let phase = d.phase, let g = Workflow.gate(phase: phase, ready: d.ready, confirmed: d.confirmed, state: state) {
            GateBox(key: key, phase: phase, gate: g.gate, enabled: g.enabled, readOnly: !Workflow.canSend(state: state))
        }
        if state == .none, begin != nil {
            replyRow("What do you want to get done? (e.g. break down WIS-1)")
        } else if state == .none && !inFight {
            Text(skin.wording.noSessionHint).font(skin.font(.label, 11)).opacity(skin.dim(0.5))
        } else if state == .none || state == .solo {
            HStack {
                Text(skin.wording.soloBossHint).font(skin.font(.label, 11)).opacity(skin.dim(0.5))
                Spacer()
                // Outside a round, a Claude session is a quick task: it pays a smaller bonus when the ticket closes.
                NavButton(label: board.round == nil ? skin.wording.quickTask : "Start Claude") { Task { await fights.start(key) } }
            }
        } else {
            replyRow(state == .ended ? "Reply to resume Claude…" : "Reply to Claude…", interruptible: state == .working)
        }
    }

    private func replyRow(_ placeholder: String, interruptible: Bool = false) -> some View {
        HStack {
            TextField(placeholder, text: $reply).textFieldStyle(.plain).onSubmit(send).focused($replyFocused)
                .onChange(of: focusTick) { replyFocused = true }
                .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.05)))
            NavButton(label: "Send", enabled: !reply.isEmpty, action: send)
            if interruptible { Chip(label: skin.wording.interrupt, on: false, color: skin.ink.danger) { Task { await fights.cancel(key) } } }
        }
    }

    /// Enter its fight, or start one / join a running one.
    @ViewBuilder private func fightRow(_ fight: FightInfo?) -> some View {
        HStack(spacing: 6) {
            if let f = fight {
                NavButton(label: skin.wording.enterFight) { nav.go(.battle(f.id)) }
            } else {
                NavButton(label: skin.wording.newFight) { Task { if let id = await fights.join(key) { nav.go(.battle(id)) } } }
                ForEach(fights.fights) { f in
                    NavButton(label: "+ Join \(f.keys.joined(separator: "·"))") { Task { if await fights.join(key, fight: f.id) != nil { nav.go(.battle(f.id)) } } }
                }
            }
        }
    }

    private func send() {
        let typed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let t = outgoing?(typed) ?? typed
        reply = ""
        Sound.relief()
        // No session yet: the first message starts one.
        if let begin, fights.session(key)?.view?.state == SessionState.none { Task { await begin(t) } } else { Task { await fights.prompt(key, t, shown: t == typed ? nil : typed) } }
    }
}

/// The gate button: at least 44 pt tall; ⌘⏎ presses it (a hidden Button carries the shortcut, as in the prep's Start).
struct GateButton: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String
    let gate: Gate
    let enabled: Bool
    /// False where the reply field carries ⌘⏎ itself (the fight).
    var shortcut = true
    var body: some View {
        let go = { Sound.relief(); Task { await fights.prompt(key, gate.text) } }
        JuicyButton(color: skin.ink.primary, lift: 1.05, radius: 12, action: go) {
            Text((enabled ? skin.wording.gates[gate] ?? "" : "working…") + (enabled ? " ⌘⏎" : "")).font(skin.font(.label, 12, .black)).textCase(skin.caps).lineLimit(1)
                .padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundColor(skin.ink.shade)
                .background(RoundedRectangle(cornerRadius: skin.r(12)).fill(skin.ink.primary))
                .glow(skin.ink.primary.opacity(0.5), 10)
                .contentShape(Rectangle())
        }
        .opacity(enabled ? 1 : 0.35).allowsHitTesting(enabled)
        .background { if shortcut { Button("") { if enabled { go() } }.keyboardShortcut(.return, modifiers: .command).opacity(0) } }
    }
}

/// The ticket's next gate above the reply box: the lead line, what it sends, and the button.
/// Read-only for sessions that cannot be messaged (solo, terminal): it shows the text to type there.
struct GateBox: View {
    @Environment(\.skin) private var skin
    let key: String
    let phase: Phase
    let gate: Gate
    let enabled: Bool
    let readOnly: Bool
    var body: some View {
        let w = skin.wording
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(w.nextLead(w.phases[phase] ?? "", phase.next.flatMap { w.phases[$0] } ?? "")).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.6))
                Text("“\(gate.text)”").font(skin.font(.body, 12)).textSelection(.enabled)
            }
            Spacer()
            if readOnly {
                Text("reply in your terminal").font(skin.font(.label, 11)).opacity(skin.dim(0.6))
            } else {
                GateButton(key: key, gate: gate, enabled: enabled)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.primary.opacity(0.08)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.primary.opacity(0.35))))
    }
}
