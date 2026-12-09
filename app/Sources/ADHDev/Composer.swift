import ADHDevCore
import SwiftUI

/// The chat's reply field: Return sends, Shift-Return adds a line, Stop while a turn runs. With `key` set, ⌘⏎ sends
/// the workflow gate and y / a / n answer a permission request while the field is empty.
struct Composer: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let placeholder: String
    let key: String?
    let working: Bool
    let send: (String) -> Void
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(skin.font(.body, 14)).lineLimit(1...8)
                .focused(focused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.command) {
                        if let k = key, let g = fights.gate(of: k), g.enabled { Sound.relief(); Task { await fights.prompt(k, g.gate.text) } }
                    } else if press.modifiers.contains(.shift) { text += "\n" } else { submit() }
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "yanYAN"), phases: .down) { press in answerFromKeyboard(press) }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.primary.opacity(0.3), lineWidth: 1.5)))
            if working, key != nil { Chip(label: skin.wording.interrupt, on: false, color: skin.ink.danger, action: stop) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func submit() {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        text = ""
        send(s)
    }

    private func answerFromKeyboard(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty, let k = key, let ch = press.characters.first, let m = fights.boss(k) else { return .ignored }
        let face = Face(card: m.boss.session, view: fights.session(k)?.view)
        guard let o = PermissionKeys.option(for: ch, in: face.permission, state: face.state, inputEmpty: text.isEmpty) else { return .ignored }
        if o.isAllow { Sound.relief() } else { Sound.release(0.5) }
        Task { await fights.answer(k, o.optionId) }
        return .handled
    }
}
