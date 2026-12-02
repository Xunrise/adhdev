import DashCore
import SwiftUI

private typealias B = Tuning.Battle

/// The bottom bar: the moves (permission options, interrupt), flee and defeat, and the input. The real field is
/// invisible; its letters are drawn so each can pop. Enter charges the text and fires it letter by letter,
/// Shift+Enter adds a line, Tab switches target, Esc leaves.
struct BattleInput: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Binding var text: String
    let battle: Battle
    let keys: [String]
    let target: String?
    let leave: () -> Void
    @State private var charging = false
    @State private var fleeing = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            moves
            field
        }
        .padding(.horizontal, 20).padding(.bottom, 20)
        .task { focused = true }
    }

    // MARK: moves

    private var moves: some View {
        HStack(spacing: 6) {
            if let t = target { Moves(key: t) }
            Text(keys.count > 1 ? "⇧⏎ new line · " + skin.cased("tab") + " switches target" : "⇧⏎ new line")
                .font(skin.font(.label, 10)).opacity(0.4).padding(.leading, 8)
            Spacer()
            NavButton(label: skin.wording.flee) { fleeing = true }
                .popover(isPresented: $fleeing) { fleeMenu }
            Text(skin.cased(skin.wording.defeat) + " \(target ?? "")").font(skin.font(.label, 10, .heavy)).opacity(0.5)
            CompleteSlider(color: skin.ink.boss) { await victory() }.id(target)
        }
    }

    private var fleeMenu: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(skin.cased(skin.wording.fleeFrom) + " \(target ?? "")").font(skin.font(.label, 11, .heavy)).opacity(0.6)
            Text("Stops its Claude session. Where does the ticket go?").font(skin.font(.body, 11)).opacity(0.6)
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

    /// The heavy slider: the boss bursts, then the daemon closes the ticket and removes it from the fight.
    private func victory() async -> Bool {
        guard let k = target, let a = battle.anim[k] else { return false }
        let look = BossLook.of(fights.session(k)?.view?.state ?? fights.boss(k)?.boss.session.state ?? .none)
        battle.anim[k]?.victoryAt = Date()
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

    private var field: some View {
        let rows = Self.rows(text)
        let count = text.count
        return ZStack {
            TextField("", text: $text, axis: .vertical).textFieldStyle(.plain).focused($focused).opacity(0.02)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { text += "\n" } else { fire() }
                    return .handled
                }
                .onKeyPress(.tab) { fights.cycleTarget(by: 1); return .handled }
                .onKeyPress(.escape) { leave(); return .handled }
            letters(rows, count: count)
                .scaleEffect(charging ? 1.12 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.45), value: count)
                .animation(.spring(response: 0.12, dampingFraction: 0.4), value: charging)
                .allowsHitTesting(false)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.primary.opacity(0.25 + min(0.6, Double(count) / 60)), lineWidth: 1.5)))
        .glow(skin.ink.primary.opacity(min(0.8, Double(count) / 40)), 16)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: rows.count)
        .onTapGesture { focused = true }
        .onChange(of: text) { old, new in
            if new.count > old.count {
                if new.last == "\n" { Sound.press() } else { Sound.type(new.count) }
                if let p = battle.layout(new).last?.1 { battle.burst(p, skin.ink.primary, 5, speed: 120) }
            } else if new.count < old.count, !charging {
                Sound.backspace()
            }
        }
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
                                .glow(skin.ink.primary, charging ? 14 : 4 + min(10, Double(count) / 4))
                                .transition(.asymmetric(insertion: .scale(scale: 2.4).combined(with: .opacity).combined(with: .offset(y: -14)), removal: .opacity))
                                .id(row.start + i)
                        }
                    } else {
                        Text(String(row.chars)).font(skin.font(.numeral, 22, .black)).foregroundColor(charging ? skin.ink.ink : skin.ink.primary)
                    }
                    if li == rows.count - 1 { Rectangle().fill(skin.ink.primary).frame(width: 10, height: 22).opacity(focused ? 0.8 : 0.2) }
                }
                .frame(height: Battle.lineH)
            }
        }
        .overlay {
            if text.isEmpty { Text(skin.wording.replyHint(target ?? "claude")).font(skin.font(.label, 16)).opacity(0.3).fixedSize() }
        }
    }

    // MARK: firing

    private func fire() {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !charging, let tk = target else { return }
        charging = true
        Sound.press()
        Task {
            try? await Task.sleep(for: .milliseconds(130))
            battle.volley(text, at: tk) {}
            text = ""
            charging = false
            await fights.prompt(tk, s)
        }
    }
}

/// The target's moves: the agent's permission options while it needs you, Interrupt while it works.
private struct Moves: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let key: String

    var body: some View {
        let face = fights.boss(key).map { Face(card: $0.boss.session, view: fights.session(key)?.view) }
        if let f = face {
            if f.state == .needs, let p = f.permission {
                Text("⚠ \(p.title ?? "permission")").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.danger).lineLimit(1)
                ForEach(p.options, id: \.optionId) { o in
                    Chip(label: o.name, on: false, color: o.isAllow ? skin.ink.good : skin.ink.danger) {
                        if o.isAllow { Sound.relief() } else { Sound.release(0.5) }
                        Task { await fights.answer(key, o.optionId) }
                    }
                }
            } else if f.state == .working {
                Chip(label: skin.wording.interrupt, on: false, color: skin.ink.danger) { Task { await fights.cancel(key) } }
            }
        }
    }
}
