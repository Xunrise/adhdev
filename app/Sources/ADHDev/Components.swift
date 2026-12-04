import ADHDevCore
import SwiftUI

/// Reusable building blocks (task view, new-task sheet, and later screens).

/// A titled card.
struct Panel<C: View>: View {
    @Environment(\.skin) private var skin
    let title: String
    /// False when the title carries text that must keep its case (a project name).
    var applyCaps = true
    @ViewBuilder let content: C
    init(_ title: String, @ViewBuilder content: () -> C) { self.title = title; self.content = content() }
    init(verbatim title: String, @ViewBuilder content: () -> C) { self.title = title; applyCaps = false; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(skin.font(.label, 10, .heavy)).textCase(applyCaps ? skin.caps : nil).opacity(skin.dim(0.55))
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.ink.opacity(0.035)).overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(skin.ink.ink.opacity(0.07))))
    }
}

/// A capsule button.
struct NavButton: View {
    @Environment(\.skin) private var skin
    let label: String
    var enabled = true
    /// False for a label that carries a name which must keep its case.
    var cased = true
    let action: () -> Void
    var body: some View {
        JuicyButton(color: skin.ink.primary, lift: 1.08, radius: 14, action: action) {
            Text(label).font(skin.font(.label, 12, .heavy)).textCase(cased ? skin.caps : nil)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(skin.ink.ink.opacity(0.06)).overlay(Capsule().stroke(skin.ink.primary.opacity(0.3))))
                .contentShape(Capsule())
        }
        .opacity(enabled ? 1 : 0.25)
        .allowsHitTesting(enabled)
    }
}

/// A toggle-like option (status, priority).
struct Chip: View {
    @Environment(\.skin) private var skin
    let label: String
    let on: Bool
    let color: Color
    let action: () -> Void
    var body: some View {
        JuicyButton(color: color, lift: 1.1, radius: 12, action: action) {
            Text(label).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).lineLimit(1).fixedSize()
                .padding(.horizontal, 9).padding(.vertical, 5)
                .foregroundColor(on ? skin.ink.shade : color)
                .background(Capsule().fill(on ? color : color.opacity(0.1)).overlay(Capsule().stroke(color.opacity(0.5))))
                .glow(on ? color : .clear, 8)
                .contentShape(Capsule())
        }
    }
}

/// A segmented capsule: the selected option sits under a primary pill that slides to the one you tap.
struct PillToggle<T: Hashable>: View {
    @Environment(\.skin) private var skin
    @Namespace private var ns
    let options: [(T, String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Text(label).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).lineLimit(1)
                    .foregroundColor(on ? skin.ink.shade : skin.ink.ink.opacity(0.6))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background {
                        if on { Capsule().fill(skin.ink.primary).glow(skin.ink.primary, 6).matchedGeometryEffect(id: "pill", in: ns) }
                    }
                    .contentShape(Capsule())
                    .onTapGesture {
                        guard !on else { return }
                        Sound.click()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { selection = value }
                    }
            }
        }
        .padding(2)
        .background(Capsule().fill(skin.ink.ink.opacity(0.06)).overlay(Capsule().stroke(skin.ink.primary.opacity(0.3))))
    }
}

/// The ☾ / ☕ switch of the top bars: Neon is the moon, Cozy is the cup. Writes `Prefs.skin`; every view follows live.
struct SkinToggle: View {
    @Environment(\.skin) private var skin
    @AppStorage(Prefs.Key.skin) private var skinID = SkinID.neon.rawValue

    var body: some View {
        let cozy = skin.id == .cozy
        JuicyButton(color: skin.ink.primary, lift: 1.1, radius: 14, action: { skinID = (cozy ? SkinID.neon : .cozy).rawValue; Sound.click() }) {
            Text(cozy ? "☾" : "☕").font(.system(size: 15))
                .frame(width: 30, height: 28)
                .background(Circle().fill(skin.ink.ink.opacity(0.06)).overlay(Circle().stroke(skin.ink.primary.opacity(0.3))))
                .contentShape(Circle())
        }
        .help(cozy ? "Switch to Neon" : "Switch to Cozy")
    }
}

/// A labelled value card; clickable when `action` is set.
struct Tile: View {
    @Environment(\.skin) private var skin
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
                Image(systemName: icon).foregroundColor(color).glow(color, 6)
                Text(title).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.6))
            }
            Text(value).font(skin.font(.numeral, 22, .black)).glow(color.opacity(0.6), 6)
                .contentTransition(.numericText()).animation(.spring(response: 0.5, dampingFraction: 0.6), value: value)
            Text(sub).font(skin.font(.label, 10)).opacity(skin.dim(0.5))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(14))
            .fill(LinearGradient(colors: [color.opacity(0.12), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(color.opacity(0.25))))
        .contentShape(RoundedRectangle(cornerRadius: skin.r(14)))
    }
}

/// The bar above a list while rows are selected: the container the Tickets and the project screens fill with actions.
struct SelectionBarShell<C: View>: View {
    @Environment(\.skin) private var skin
    /// A capsule over the content instead of a strip above it.
    var floating = false
    @ViewBuilder let content: C
    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background {
                if floating {
                    Capsule().fill(skin.ink.bg).overlay(Capsule().fill(skin.ink.primary.opacity(0.14))).overlay(Capsule().stroke(skin.ink.primary.opacity(0.4)))
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                } else {
                    RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.primary.opacity(0.1))
                }
            }
    }
}

/// Searchable list of ADHDev projects (`project.list`); selects the first when nothing is chosen (unless `pickFirst` is off).
struct ProjectPicker: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @Binding var project: String
    /// Offers "+ Create project" for a typed name that does not exist yet.
    var allowNew = false
    /// False when the caller has its own default and an empty choice must stay empty.
    var pickFirst = true
    @State private var all: [String] = []
    @State private var q = ""
    private var newName: String { q.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Search projects…", text: $q).textFieldStyle(.plain)
                .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if allowNew, !newName.isEmpty, !all.contains(where: { $0.caseInsensitiveCompare(newName) == .orderedSame }) {
                        Text("+ Create project “\(newName)”").font(skin.font(.label, 12, .heavy)).foregroundColor(skin.ink.primary)
                            .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { project = newName; Sound.click(); Haptics.tap() }
                    }
                    ForEach(all.filter { q.isEmpty || $0.localizedCaseInsensitiveContains(q) }, id: \.self) { p in
                        Text(p).font(skin.font(.label, 12, p == project ? .heavy : .regular))
                            .foregroundColor(p == project ? skin.ink.primary : skin.ink.ink)
                            .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: skin.r(6)).fill(p == project ? skin.ink.primary.opacity(0.15) : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { project = p; Sound.click(); Haptics.tap() }
                    }
                }
            }
            .frame(height: 170)
        }
        .task { all = await store.projects(); if project.isEmpty, !allowNew, pickFirst { project = all.first ?? "" } }
    }
}

/// The undo offer after a completion, for the undo-toast setting's seconds, ⌘Z.
struct UndoToast: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store

    var body: some View {
        ZStack {
            if let d = store.undoOffer {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(skin.ink.good)
                    Text(d.title).font(skin.font(.body, 12, .medium)).lineLimit(1).frame(maxWidth: 420, alignment: .leading)
                    JuicyButton(color: skin.ink.primary, lift: 1.1, radius: 6, action: { Task { await store.undo(d.ref) } }) {
                        Text("Undo  ⌘Z").font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.primary)
                            .padding(4).contentShape(Rectangle())
                    }
                    .keyboardShortcut("z", modifiers: .command)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(skin.ink.shade.opacity(0.85)).overlay(Capsule().stroke(skin.ink.ink.opacity(0.15))))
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

/// The five workflow phases of a ticket: past green with a tick, the current one filled, the rest dashed.
struct PhaseStepper: View {
    @Environment(\.skin) private var skin
    let phase: Phase
    var body: some View {
        let all = Phase.allCases, at = all.firstIndex(of: phase) ?? 0
        HStack(spacing: 0) {
            ForEach(Array(all.enumerated()), id: \.offset) { i, p in
                if i > 0 { Rectangle().fill(i <= at ? skin.ink.good : skin.ink.ink.opacity(0.2)).frame(width: 14, height: 2) }
                let c = i < at ? skin.ink.good : skin.ink.primary
                Text((i < at ? "✓ " : "") + (skin.wording.phases[p] ?? p.rawValue))
                    .font(skin.font(.label, 10, .heavy)).textCase(skin.caps).lineLimit(1).fixedSize()
                    .foregroundColor(i == at ? skin.ink.shade : i < at ? c : skin.ink.ink.opacity(0.5))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background {
                        if i == at { Capsule().fill(c) }
                        else if i < at { Capsule().fill(c.opacity(0.12)).overlay(Capsule().stroke(c.opacity(0.5))) }
                        else { Capsule().strokeBorder(skin.ink.ink.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                    }
            }
        }
    }
}

extension WhereState.Tone {
    func color(_ ink: Ink) -> Color {
        switch self {
        case .xp: ink.xp
        case .warn: ink.warn
        case .primary: ink.primary
        case .good: ink.good
        case .danger: ink.danger
        }
    }
}
