import ADHDevCore
import SwiftUI

private typealias B = Tuning.Battle

/// The bottom bar, full width: the answer pin, then target chip, input, Interrupt, Flee and the defeat hold-release, then a
/// hint row. The real field is invisible; its letters are drawn so each can pop. Enter charges the text and fires it
/// letter by letter (with the answer pin set, as an answer to that question), Shift+Enter adds a line.
struct BottomBar: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Binding var text: String
    let battle: Battle
    let ui: FightUI
    let keys: [String]
    let target: String?
    var focus: FocusState<FightFocus?>.Binding
    let escape: () -> Void
    @State private var charging = false
    @State private var fleeing = false

    var body: some View {
        VStack(spacing: 8) {
            if let pin = ui.answering, pin.key == target { answerPin(pin) }
            HStack(spacing: 10) {
                targetChip
                field
                if let t = target { Interrupt(key: t) }
                NavButton(label: skin.wording.flee) { fleeing = true }
                    .popover(isPresented: $fleeing) { fleeMenu }
                let boss = target.flatMap { fights.boss($0)?.boss }
                if Workflow.fleeing(phase: boss?.phase, pr: boss?.pr) {
                    EmptyView()
                } else if Workflow.defeatUnlocked(phase: boss?.phase) {
                    Text(skin.cased(skin.wording.defeat) + " \(target ?? "")").font(skin.font(.label, 10, .heavy)).opacity(skin.dim(0.5))
                    HoldRelease(color: skin.ink.boss, doneLabel: skin.cased(skin.wording.defeat)) { await victory() }.id(target)
                } else {
                    Text(skin.wording.defeatLocked).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).lineLimit(1).minimumScaleFactor(0.6)
                        .frame(width: Tuning.Hold.width, height: Tuning.Hold.height)
                        .background(Capsule().stroke(skin.ink.boss.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                        .opacity(skin.dim(0.5))
                }
            }
            hints
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        .task { focus.wrappedValue = .input }
    }

    // MARK: pieces

    private var targetChip: some View {
        Text("➜ \(target ?? "—")").font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.boss)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Capsule().fill(skin.ink.boss.opacity(0.14)))
    }

    private func answerPin(_ pin: AnswerPin) -> some View {
        HStack(spacing: 8) {
            Text("↳ \(skin.wording.answering) \(pin.number) · ").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.boss)
            Text(pin.question).font(skin.font(.body, 12)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Button { ui.answering = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).padding(4) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.boss.opacity(0.12)).overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(skin.ink.boss.opacity(0.4))))
    }

    private var hints: some View {
        HStack(spacing: 0) {
            Text("⏎ send · ⇧⏎ new line" + (keys.count > 1 ? " · " + skin.cased("tab") + " target" : "") + " · ⎵ read · ⌃⇥ clean/verbose · ⌘I ticket · ⌘F search · esc back")
                .font(skin.font(.label, 10)).opacity(skin.dim(0.4))
            Spacer()
        }
    }

    private var fleeMenu: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(skin.cased(skin.wording.fleeFrom) + " \(target ?? "")").font(skin.font(.label, 11, .heavy)).opacity(skin.dim(0.6))
            Text("Stops its Claude session. Where does the ticket go?").font(skin.font(.body, 11)).opacity(skin.dim(0.6))
            HStack(spacing: 6) {
                ForEach([("canceled", skin.ink.danger), ("todo", skin.ink.primary), ("backlog", skin.ink.muted)], id: \.0) { status, color in
                    Chip(label: status, on: false, color: color) {
                        fleeing = false
                        guard let k = target else { return }
                        Sound.release(0.6)
                        Task { await fights.flee(k, to: status) }
                    }
                }
            }
        }
        .padding(14)
    }

    /// Hold-release fired: the boss bursts, then the daemon closes the ticket and removes it from the fight.
    private func victory() async -> Bool {
        guard let k = target, let a = battle.anim[k] else { return false }
        let look = BossLook.of(fights.session(k)?.view?.state ?? fights.boss(k)?.boss.session.state ?? .none)
        battle.anim[k]?.victoryAt = Date()
        battle.tuckedAt = Date()
        battle.burst(a.pos, skin.crab(look), 60, speed: 420)
        battle.burst(a.pos, skin.ink.ink, 30, speed: 300)
        battle.shake(14)
        Sound.victory()
        try? await Task.sleep(for: .seconds(1.6))
        let ok = await fights.defeat(k)
        if !ok { battle.anim[k]?.victoryAt = nil }
        return ok
    }

    // MARK: field

    /// The real text field, nearly invisible: the letters are drawn over it.
    private var inputField: some View {
        TextField("", text: $text, axis: .vertical).textFieldStyle(.plain).focused(focus, equals: .input).opacity(0.02)
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.command) {
                    if let t = target, let g = fights.gate(of: t), g.enabled { Sound.relief(); Task { await fights.prompt(t, g.gate.text) } }
                } else if press.modifiers.contains(.shift) { text += "\n" } else { fire() }
                return .handled
            }
            .onKeyPress(.tab, phases: [.down, .repeat]) { press in
            // ⌃⇥ is the Clean/Verbose shortcut.
            if press.modifiers.contains(.control) { return .ignored }
            fights.cycleTarget(by: NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
            return .handled
        }
            .onKeyPress(.escape) { escape(); return .handled }
            .onKeyPress(.space) {
                guard text.isEmpty else { return .ignored }
                ui.reading.toggle()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "yanYAN"), phases: .down) { press in answerFromKeyboard(press) }
    }

    private var field: some View {
        let rows = Self.rows(text)
        let count = text.count
        return ZStack {
            inputField
            letters(rows, count: count)
                .scaleEffect(charging && skin.motion.letterPop ? 1.12 : 1)
                .animation(skin.motion.letterPop ? .spring(response: 0.22, dampingFraction: 0.45) : .easeOut(duration: 0.25), value: count)
                .animation(skin.motion.letterPop ? .spring(response: 0.12, dampingFraction: 0.4) : .easeOut(duration: 0.2), value: charging)
                .allowsHitTesting(false)
            if count > 0, !skin.wording.ammo(count).isEmpty {
                Text(skin.wording.ammo(count)).font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary).opacity(skin.dim(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, 10).allowsHitTesting(false)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.primary.opacity(0.25 + min(0.6, Double(count) / 60)), lineWidth: 1.5)))
        .glow(skin.ink.primary.opacity(skin.motion.letterPop ? min(0.8, Double(count) / 40) : 0), 16)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: rows.count)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("fight")) } action: { battle.inputFrame = $0 }
        .onTapGesture { focus.wrappedValue = .input }
        .onChange(of: text) { old, new in
            if new.count > old.count {
                battle.lastTyped = Date()
                if new.last == "\n" { Sound.press() } else { Sound.type(new.count) }
                if let p = battle.layout(new).last?.1 { battle.burst(p, skin.ink.primary, 5, speed: 120, fight: true) }
            } else if new.count < old.count, !charging {
                Sound.backspace()
            }
        }
    }

    /// y / a / n answer the target's permission, only while the input is empty.
    private func answerFromKeyboard(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty, let k = target, let ch = press.characters.first, let m = fights.boss(k) else { return .ignored }
        let face = Face(card: m.boss.session, view: fights.session(k)?.view)
        guard let o = PermissionKeys.option(for: ch, in: face.permission, state: face.state, inputEmpty: text.isEmpty) else { return .ignored }
        if o.isAllow { Sound.relief() } else { Sound.release(0.5) }
        Task { await fights.answer(k, o.optionId) }
        return .handled
    }

    private struct Row { let start: Int; let chars: [Character] }

    private static func rows(_ text: String) -> [Row] {
        var offset = 0
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { l in
            defer { offset += l.count + 1 }
            return Row(start: offset, chars: Array(l))
        }
    }

    /// One popping glyph per letter; a long message falls back to plain lines (hundreds of shadowed glyphs per
    /// keystroke would cost more than the pop is worth).
    @ViewBuilder private func letters(_ rows: [Row], count: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { li, row in
                HStack(spacing: 0) {
                    if count <= B.poppingLetters {
                        ForEach(Array(row.chars.enumerated()), id: \.offset) { i, c in
                            Text(String(c)).font(skin.font(.numeral, 22, .black))
                                .frame(width: Battle.charW, height: Battle.lineH)
                                .foregroundColor(charging ? skin.ink.ink : skin.ink.primary)
                                .glow(skin.motion.letterPop ? skin.ink.primary : .clear, charging ? 14 : 4 + min(10, Double(count) / 4))
                                .transition(.asymmetric(
                                    insertion: skin.motion.letterPop ? .scale(scale: 2.4).combined(with: .opacity).combined(with: .offset(y: -14))
                                        : .opacity.combined(with: .offset(y: 6)),
                                    removal: .opacity))
                                .id(row.start + i)
                        }
                    } else {
                        Text(String(row.chars)).font(skin.font(.numeral, 22, .black)).foregroundColor(charging ? skin.ink.ink : skin.ink.primary)
                    }
                    if li == rows.count - 1 { Rectangle().fill(skin.ink.primary).frame(width: 10, height: 22).opacity(focus.wrappedValue == .input ? 0.8 : 0.2) }
                }
                .frame(height: Battle.lineH)
            }
        }
        .overlay {
            if text.isEmpty { Text(skin.wording.replyHint(target ?? "claude")).font(skin.font(.label, 16)).opacity(skin.dim(0.3)).fixedSize() }
        }
    }

    // MARK: firing

    private func fire() {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !charging, let tk = target else { return }
        let message = ui.answering.flatMap { $0.key == tk ? Answering.compose(question: $0.question, reply: s) : nil } ?? s
        charging = true
        Sound.press()
        Task {
            try? await Task.sleep(for: .milliseconds(130))
            battle.volley(text, at: tk) {}
            text = ""
            ui.answering = nil
            charging = false
            await fights.prompt(tk, message)
        }
    }
}

/// Interrupt, while the target works.
private struct Interrupt: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String

    var body: some View {
        if let m = fights.boss(key), Face(card: m.boss.session, view: fights.session(key)?.view).state == .working {
            Chip(label: skin.wording.interrupt, on: false, color: skin.ink.danger) { Task { await fights.cancel(key) } }
        }
    }
}

extension FightStore {
    /// The target's workflow gate; nil while a permission request waits (it takes the strip, and ⌘⏎).
    func gate(of key: String) -> (gate: Gate, enabled: Bool)? {
        guard let b = boss(key)?.boss else { return nil }
        let face = Face(card: b.session, view: session(key)?.view)
        if face.state == .needs, face.permission != nil { return nil }
        return Workflow.gate(phase: b.phase, ready: b.ready, confirmed: b.confirmed, state: face.state)
    }
}

/// When the target asks for a permission: the request and Allow / Always / Deny, marked y / a / n.
struct PermissionStrip: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String

    var body: some View {
        let face = fights.boss(key).map { Face(card: $0.boss.session, view: fights.session(key)?.view) }
        Group {
            if let face, face.state == .needs, let p = face.permission {
                HStack(spacing: 10) {
                    Text("⚠ \(key) \(skin.wording.wantsTo) \(p.title ?? "use a tool")").font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.danger).lineLimit(1)
                    Spacer(minLength: 8)
                    ForEach(p.options, id: \.optionId) { o in
                        Chip(label: o.name + mark(o), on: false, color: o.isAllow ? skin.ink.good : skin.ink.danger) {
                            if o.isAllow { Sound.relief() } else { Sound.release(0.5) }
                            Task { await fights.answer(key, o.optionId) }
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.danger.opacity(0.1)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.danger.opacity(0.6), lineWidth: 1.5)))
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let phase = fights.boss(key)?.boss.phase, let g = fights.gate(of: key) {
                gateStrip(phase, g)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: face?.permission)
    }

    private func gateStrip(_ phase: Phase, _ g: (gate: Gate, enabled: Bool)) -> some View {
        let w = skin.wording
        return HStack(spacing: 10) {
            Text(key).font(skin.font(.code, 12, .black)).foregroundColor(skin.ink.primary)
            Text("\(w.phases[phase] ?? "") · \(g.enabled ? "ready" : "working…")").font(skin.font(.label, 11, .heavy)).textCase(skin.caps)
            Text("sends “\(g.gate.text)”").font(skin.font(.body, 11)).opacity(skin.dim(0.6)).lineLimit(1)
            Spacer(minLength: 8)
            Text(w.orTypeReply).font(skin.font(.label, 10)).opacity(skin.dim(0.5))
            GateButton(key: key, gate: g.gate, enabled: g.enabled, shortcut: false)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.primary.opacity(0.08)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.primary.opacity(0.4), lineWidth: 1.5)))
        .padding(.horizontal, 16)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func mark(_ o: PermissionOption) -> String {
        switch o.kind {
        case "allow_once": " y"
        case "allow_always": " a"
        case "reject_once", "reject_always": " n"
        default: ""
        }
    }
}
