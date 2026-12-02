import DashCore
import SwiftUI

/// Reusable building blocks (task view, new-task sheet, and later screens).

/// A titled card.
struct Panel<C: View>: View {
    let title: String
    @ViewBuilder let content: C
    init(_ title: String, @ViewBuilder content: () -> C) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 10, weight: .heavy, design: .monospaced)).opacity(0.55)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.035)).overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.07))))
    }
}

/// A capsule button.
struct NavButton: View {
    let label: String
    var enabled = true
    let action: () -> Void
    var body: some View {
        JuicyButton(color: .cyan, lift: 1.08, radius: 14, action: action) {
            Text(label).font(.system(size: 12, weight: .heavy, design: .monospaced))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(.white.opacity(0.06)).overlay(Capsule().stroke(.cyan.opacity(0.3))))
                .contentShape(Capsule())
        }
        .opacity(enabled ? 1 : 0.25)
        .allowsHitTesting(enabled)
    }
}

/// A toggle-like option (status, priority).
struct Chip: View {
    let label: String
    let on: Bool
    let color: Color
    let action: () -> Void
    var body: some View {
        JuicyButton(color: color, lift: 1.1, radius: 12, action: action) {
            Text(label).font(.system(size: 10, weight: .heavy, design: .monospaced))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .foregroundColor(on ? .black : color)
                .background(Capsule().fill(on ? color : color.opacity(0.1)).overlay(Capsule().stroke(color.opacity(0.5))))
                .shadow(color: on ? color : .clear, radius: 8)
                .contentShape(Capsule())
        }
    }
}

/// A labelled value card; clickable when `action` is set.
struct Tile: View {
    let icon: String, title: String, value: String, sub: String, color: Color
    var action: (() -> Void)?
    var body: some View {
        if let action {
            JuicyButton(color: color, radius: 14, action: action) { card }
        } else {
            card
        }
    }
    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundColor(color).shadow(color: color, radius: 6)
                Text(title).font(.system(size: 10, weight: .heavy, design: .monospaced)).opacity(0.6)
            }
            Text(value).font(.system(size: 22, weight: .black, design: .monospaced)).shadow(color: color.opacity(0.6), radius: 6)
                .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: value)
            Text(sub).font(.system(size: 10, design: .monospaced)).opacity(0.5)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14)
            .fill(LinearGradient(colors: [color.opacity(0.12), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(color.opacity(0.25))))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// Searchable list of cockpit projects (`project.list`); selects the first when nothing is chosen.
struct ProjectPicker: View {
    @Environment(BoardStore.self) private var store
    @Binding var project: String
    @State private var all: [String] = []
    @State private var q = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Search projects…", text: $q).textFieldStyle(.plain)
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(all.filter { q.isEmpty || $0.localizedCaseInsensitiveContains(q) }, id: \.self) { p in
                        Text(p).font(.system(size: 12, weight: p == project ? .heavy : .regular, design: .monospaced))
                            .foregroundColor(p == project ? .cyan : .white)
                            .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(p == project ? Color.cyan.opacity(0.15) : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { project = p; Sound.click(); Haptics.tap() }
                    }
                }
            }
            .frame(height: 170)
        }
        .task { all = await store.projects(); if project.isEmpty { project = all.first ?? "" } }
    }
}

/// The undo offer after a completion, for the undo-toast setting's seconds, ⌘Z.
struct UndoToast: View {
    @Environment(BoardStore.self) private var store

    var body: some View {
        ZStack {
            if let d = store.undoOffer {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                    Text(d.title).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: 420, alignment: .leading)
                    JuicyButton(color: .cyan, lift: 1.1, radius: 6, action: { Task { await store.undo(d.ref) } }) {
                        Text("UNDO  ⌘Z").font(.system(size: 11, weight: .heavy, design: .monospaced)).foregroundColor(.cyan)
                            .padding(4).contentShape(Rectangle())
                    }
                    .keyboardShortcut("z", modifiers: .command)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(Color.black.opacity(0.85)).overlay(Capsule().stroke(.white.opacity(0.15))))
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: d.id) {
                    try? await Task.sleep(for: .seconds(Prefs.double(Prefs.Key.undoSeconds)))
                    if !Task.isCancelled, store.undoOffer?.id == d.id { store.undoOffer = nil }
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: store.undoOffer?.id)
    }
}
