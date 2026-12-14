import ADHDevCore
import SwiftUI

/// Reusable building blocks (task view, new-task sheet, and later screens).

/// A titled card: the prototype's card (fill, hairline, radius 10) under a spaced-capitals label.
struct Panel<C: View>: View {
    let title: String
    /// False when the title carries text that must keep its case (a project name).
    var applyCaps = true
    @ViewBuilder let content: C
    init(_ title: String, @ViewBuilder content: () -> C) { self.title = title; self.content = content() }
    init(verbatim title: String, @ViewBuilder content: () -> C) { self.title = title; applyCaps = false; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(applyCaps ? title.uppercased() : title).font(Skin.micro).tracking(1).foregroundStyle(Skin.dim)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .planCard()
    }
}

extension View {
    /// The prototype's card: `card` fill, one hairline, radius 10.
    func planCard(selected: Bool = false, radius: CGFloat = Skin.radiusLg) -> some View {
        background(selected ? Skin.cardSelected : Skin.card, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(selected ? Skin.blue : Skin.line, lineWidth: 1))
    }
}

/// A flat outlined button, as `SmallButton`; `enabled` dims it and turns off the click.
struct NavButton: View {
    let label: String
    var enabled = true
    /// Kept for old call sites: labels are never forced into capitals now.
    var cased = true
    let action: () -> Void
    var body: some View {
        SmallButton(label, action: action).opacity(enabled ? 1 : 0.3).allowsHitTesting(enabled)
    }
}

/// A toggle-like option (status, priority): the colour names the option, filled text and outline when on.
struct Chip: View {
    let label: String
    let on: Bool
    let color: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(Skin.sans(11, on ? .semibold : .regular)).lineLimit(1).fixedSize()
                .padding(.horizontal, 9).frame(height: 24)
                .foregroundStyle(on ? color : Skin.dim)
                .background(on ? color.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? color : Skin.lineStrong, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A segmented control in the mode pill's look: the chosen option is blue on the selection tint.
struct PillToggle<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Button { selection = value } label: {
                    Text(label).font(Skin.caption).lineLimit(1).foregroundStyle(on ? Skin.blue : Skin.dim)
                        .padding(.horizontal, 12).padding(.vertical, 3)
                        .background(on ? Skin.selection : .clear, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusXl).stroke(Skin.line, lineWidth: 1))
    }
}

/// A labelled value card: a small label (its colour a dot), the figure, a line under it; clickable when `action` is set.
struct Tile: View {
    /// Kept for old call sites; the prototype's cards carry no icons.
    var icon = ""
    let title: String, value: String, sub: String, color: Color
    var action: (() -> Void)?
    init(icon: String = "", title: String, value: String, sub: String, color: Color, action: (() -> Void)? = nil) {
        self.icon = icon; self.title = title; self.value = value; self.sub = sub; self.color = color; self.action = action
    }
    var body: some View {
        if let action { Button(action: action) { card }.buttonStyle(.plain) } else { card }
    }
    private var card: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(title.uppercased()).font(Skin.micro).tracking(1).foregroundStyle(Skin.dim)
            }
            Text(value).font(Skin.sans(22, .bold)).foregroundStyle(Skin.ink)
            Text(sub).font(Skin.micro).foregroundStyle(Skin.dim)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .planCard()
        .contentShape(RoundedRectangle(cornerRadius: Skin.radiusLg))
    }
}

/// The bar above a list while rows are selected: the container the Tickets and the project screens fill with actions.
struct SelectionBarShell<C: View>: View {
    /// A pill over the content instead of a strip above it.
    var floating = false
    @ViewBuilder let content: C
    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Skin.cardRaised, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
            .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(Skin.lineStrong, lineWidth: 1))
    }
}

/// Searchable list of ADHDev projects (`project.list`); selects the first when nothing is chosen (unless `pickFirst` is off).
struct ProjectPicker: View {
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
                .font(Skin.ui).padding(8).planCard(radius: Skin.radiusLg)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if allowNew, !newName.isEmpty, !all.contains(where: { $0.caseInsensitiveCompare(newName) == .orderedSame }) {
                        Text("+ Create project “\(newName)”").font(Skin.sans(12, .semibold)).foregroundColor(Skin.blue)
                            .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { project = newName; Sound.click(); Haptics.tap() }
                    }
                    ForEach(all.filter { q.isEmpty || $0.localizedCaseInsensitiveContains(q) }, id: \.self) { p in
                        Text(p).font(Skin.sans(12, p == project ? .semibold : .regular))
                            .foregroundColor(p == project ? Skin.blue : Skin.ink)
                            .padding(.vertical, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(p == project ? Skin.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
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
    @Environment(BoardStore.self) private var store

    var body: some View {
        ZStack {
            if let d = store.undoOffer {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").foregroundColor(Skin.green)
                    Text(d.title).font(Skin.ui).lineLimit(1).frame(maxWidth: 420, alignment: .leading)
                    SmallButton("Undo  ⌘Z", primary: true) { Task { await store.undo(d.ref) } }
                        .keyboardShortcut("z", modifiers: .command)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .planCard(radius: Skin.radiusXl)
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

/// The five workflow phases of a ticket as outlined badges: past green with a tick, the current one blue, the rest dashed.
struct PhaseStepper: View {
    let phase: Phase
    var body: some View {
        let all = Phase.allCases, at = all.firstIndex(of: phase) ?? 0
        HStack(spacing: 6) {
            ForEach(Array(all.enumerated()), id: \.offset) { i, p in
                let c = i < at ? Skin.green : i == at ? Skin.blue : Skin.faint
                Text((i < at ? "✓ " : "") + (Skin.wording.phases[p] ?? p.rawValue))
                    .font(Skin.sans(10, .bold)).tracking(0.4).lineLimit(1).fixedSize()
                    .foregroundStyle(c)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(i == at ? Skin.selection : .clear, in: RoundedRectangle(cornerRadius: Skin.radiusXs))
                    .overlay {
                        if i > at { RoundedRectangle(cornerRadius: Skin.radiusXs).strokeBorder(c, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                        else { RoundedRectangle(cornerRadius: Skin.radiusXs).stroke(c, lineWidth: 1) }
                    }
            }
        }
    }
}

extension WhereState.Tone {
    var color: Color {
        switch self {
        case .xp: Skin.purple
        case .warn: Skin.amber
        case .primary: Skin.blue
        case .good: Skin.green
        case .danger: Skin.red
        }
    }
}
