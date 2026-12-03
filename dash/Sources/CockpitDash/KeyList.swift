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
                guard !nav.picking, nav.pane == .main else { return }
                switch c.action {
                case .move(let m):
                    selected = ListNav.apply(m, from: selected, in: refs)
                    if let s = selected { Sound.hover(0); withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s) } }
                case .open:
                    if let s = selected, refs.contains(s) { Sound.press(); Sound.relief(); open(s) }
                case .search, .cancel: break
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

/// `/` on a list: a fuzzy filter field. ⏎ keeps the filter and hands the keyboard back to the list; esc (in the
/// field or the list) drops it.
struct ListFilter: View {
    @Environment(\.skin) private var skin
    @Environment(Navigator.self) private var nav
    @Binding var query: String
    @State private var open = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack {
            if open || !query.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease").opacity(skin.dim(0.5))
                    TextField("Filter this list…", text: $query).textFieldStyle(.plain).font(skin.font(.body, 13)).focused($focused)
                        .onSubmit { focused = false }
                        .onKeyPress(.escape) { clear(); return .handled }
                    Text(focused ? "⏎ keep · esc clear" : "/ edit · esc clear").font(skin.font(.label, 10)).opacity(skin.dim(0.4))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(skin.ink.primary.opacity(focused ? 0.6 : 0.15))))
                .padding(.top, 14)
                .transition(.opacity)
            }
        }
        .onChange(of: nav.listCommand) { _, c in
            guard !nav.picking, nav.pane == .main else { return }
            switch c.action {
            case .search:
                open = true
                Task { focused = true }  // the field exists from the next update on
            case .cancel: clear()
            default: break
            }
        }
        .onChange(of: focused) { _, f in if !f, query.isEmpty { open = false } }
    }

    private func clear() { query = ""; open = false; focused = false }
}
