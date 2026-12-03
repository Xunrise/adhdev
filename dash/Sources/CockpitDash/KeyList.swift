import DashCore
import SwiftUI

extension View {
    /// Keyboard selection for a list: applies the keys posted to `Navigator.list` to `selected`, scrolls the row
    /// into view, and calls `open` on ⏎. Rows carry `.id(ref)` and `.keySelected(_:)`.
    func keyList(_ refs: [String], selected: Binding<String?>, open: @escaping (String) -> Void) -> some View {
        modifier(KeyList(refs: refs, selected: selected, open: open))
    }

    /// The ring on the keyboard-selected row.
    func keySelected(_ on: Bool, radius: CGFloat = 10) -> some View { modifier(KeySelected(on: on, radius: radius)) }
}

private struct KeyList: ViewModifier {
    @Environment(Navigator.self) private var nav
    let refs: [String]
    @Binding var selected: String?
    let open: (String) -> Void

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: nav.listCommand) { _, c in
                guard !nav.picking else { return }
                switch c.action {
                case .move(let m):
                    selected = ListNav.apply(m, from: selected, in: refs)
                    if let s = selected { Sound.hover(0); withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s) } }
                case .open:
                    if let s = selected, refs.contains(s) { Sound.press(); Sound.relief(); open(s) }
                }
            }
        }
    }
}

private struct KeySelected: ViewModifier {
    @Environment(\.skin) private var skin
    let on: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay(
            RoundedRectangle(cornerRadius: skin.r(radius)).stroke(skin.ink.primary, lineWidth: 1.5).glow(skin.ink.primary, 5)
                .opacity(on ? 1 : 0).allowsHitTesting(false))
    }
}
