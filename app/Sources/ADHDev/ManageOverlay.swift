import ADHDevCore
import SwiftUI

/// One setting of the overlay: its label and how it is edited.
struct ManageField: Identifiable {
    enum Kind {
        /// `blank` names the unset state ("Inherit", "none"); nil when the field always has a value.
        case choice([(value: String, label: String)], blank: String?)
        case text, date, colour
    }
    let key: SettingKey
    let label: String
    var kind = Kind.text
    var placeholder = ""
    var id: SettingKey { key }
}

struct ManageColumn: Identifiable {
    let title: String
    let fields: [ManageField]
    var id: String { title }
}

/// The settings overlay of an account or a project, driven by a `ManageDraft`. Fields that differ from the saved
/// value are marked (warn colour, ●, "was: …"); Cancel, esc and the backdrop revert and close, Save persists and
/// closes. `extra` is the last column (import).
struct ManageOverlay<Extra: View>: View {
    @Environment(Navigator.self) private var nav
    let title: String
    @Binding var draft: ManageDraft
    let columns: [ManageColumn]
    var extraTitle: String?
    /// Persists the draft; false keeps the overlay open (the failure shows in the top bar).
    let onSave: (ManageDraft) async -> Bool
    /// Called once the closing animation has finished.
    let onClose: () -> Void
    @ViewBuilder let extra: () -> Extra

    private enum Phase { case enter, shown, leave }
    @State private var phase = Phase.enter
    @State private var risen = false
    @State private var glow = 0.0
    @State private var saving = false
    @State private var columnsHeight = 400.0
    private static var maxHeight: Double { 560 }

    var body: some View {
        let m = Skin.motion
        ZStack {
            Skin.card.opacity(0.55).ignoresSafeArea()
                .opacity(phase == .shown ? 1 : 0)
                .animation(.easeOut(duration: Tuning.Manage.backdropFade), value: phase)
                .onTapGesture { dismiss() }
            panel
                .scaleEffect(phase == .shown ? 1 : phase == .enter ? Tuning.Manage.openScale : Tuning.Manage.closeScale)
                .offset(y: phase == .enter ? Tuning.Manage.enterOffset : 0)
                .opacity(phase == .shown ? 1 : 0)
                .animation(phase == .leave ? .easeIn(duration: Tuning.Manage.closeDuration)
                           : .spring(response: m.manageResponse, dampingFraction: m.manageDamping), value: phase)
        }
        .onAppear {
            nav.managing = true
            phase = .shown
            risen = true
            guard m.manageGlow else { return }
            Task {
                try? await Task.sleep(for: .seconds(m.manageResponse * 0.6))
                withAnimation(.easeOut(duration: Tuning.Manage.glowRise)) { glow = 1 }
                try? await Task.sleep(for: .seconds(Tuning.Manage.glowRise))
                withAnimation(.easeIn(duration: Tuning.Manage.glowFade)) { glow = 0 }
            }
        }
        .onDisappear { nav.managing = false }
    }

    private func dismiss(revert: Bool = true) {
        guard phase != .leave else { return }
        if revert { draft.revert() }
        phase = .leave
        Task {
            try? await Task.sleep(for: .seconds(Tuning.Manage.closeDuration))
            onClose()
        }
    }

    private func save() {
        guard draft.isDirty, !saving else { return }
        saving = true
        Task {
            let ok = await onSave(draft)
            saving = false
            if ok { dismiss(revert: false) }
        }
    }

    // MARK: Panel

    private var panel: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Skin.ink.opacity(0.1))
            // Only as tall as the columns, up to `maxHeight`; scrolls beyond that.
            ScrollView {
                columnsRow.background(GeometryReader { Color.clear.preference(key: ColumnsHeight.self, value: $0.size.height) })
            }
            .onPreferenceChange(ColumnsHeight.self) { columnsHeight = $0 }
            .frame(height: min(columnsHeight, Self.maxHeight))
        }
        .frame(maxWidth: Tuning.Manage.width)
        .background(RoundedRectangle(cornerRadius: 16).fill(Skin.bg))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Skin.blue.opacity(0.15 + 0.85 * glow), lineWidth: 1 + glow)
            .glow(Skin.blue.opacity(glow), Tuning.Manage.glowRadius * glow))
        .shadow(color: Skin.shadow.opacity(0.5), radius: 30, y: 10)
        .padding(30)
    }

    private var columnsRow: some View {
        HStack(alignment: .top, spacing: 22) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { i, c in column(c).rise(risen, index: i) }
            if extraTitle != nil { extraColumn.rise(risen, index: columns.count) }
        }
        .padding(20)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text(title).font(Skin.sans(17, .bold)).lineLimit(1)
            if draft.isDirty {
                Text(Skin.wording.manageUnsaved(draft.count)).font(Skin.sans(11, .heavy)).foregroundColor(Skin.amber)
                    .transition(.opacity)
                NavButton(label: Skin.wording.manageRevert) { draft.revert() }
            }
            Spacer()
            NavButton(label: Skin.wording.manageCancel) { dismiss() }.keyboardShortcut(.cancelAction)
            NavButton(label: Skin.wording.manageSave(draft.count), enabled: draft.isDirty && !saving) { save() }
                .keyboardShortcut("s", modifiers: .command)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .animation(.easeOut(duration: 0.15), value: draft.isDirty)
    }

    private func column(_ c: ManageColumn) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(c.title).font(Skin.sans(10, .heavy)).textCase(.uppercase).opacity(0.55)
            ForEach(c.fields) { field($0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var extraColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(extraTitle ?? "").font(Skin.sans(10, .heavy)).textCase(.uppercase).opacity(0.55)
            extra()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Fields

    private func field(_ f: ManageField) -> some View {
        let changed = draft.changed(f.key)
        let value = Binding(get: { draft[f.key] }, set: { draft[f.key] = $0 })
        return VStack(alignment: .leading, spacing: 4) {
            Text((changed ? "● " : "") + f.label).font(Skin.sans(10, .heavy))
                .foregroundColor(changed ? Skin.amber : Skin.ink).opacity(changed ? 1 : 0.6)
            control(f, value: value, changed: changed)
            if let was = draft.was(f.key) {
                Text(Skin.wording.manageWas(was)).font(Skin.sans(10)).foregroundColor(Skin.amber).lineLimit(2)
            }
        }
    }

    @ViewBuilder private func control(_ f: ManageField, value: Binding<String>, changed: Bool) -> some View {
        switch f.kind {
        case .text: textBox(f.placeholder, value, changed)
        case .date: textBox("YYYY-MM-DD", value, changed)
        case .choice(let options, let blank):
            Menu {
                if let blank { Button(blank) { value.wrappedValue = "" } }
                ForEach(options, id: \.value) { o in Button(o.label) { value.wrappedValue = o.value } }
            } label: {
                HStack {
                    Text(options.first { $0.value == value.wrappedValue }?.label ?? blank ?? value.wrappedValue)
                        .font(Skin.sans(12)).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(Skin.sans(9)).opacity(0.5)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(box(changed)).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        case .colour:
            HStack(spacing: 6) {
                ForEach(SettingKey.palette, id: \.self) { hex in
                    let c = Skin.account(hex)
                    Circle().fill(c).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(Skin.ink, lineWidth: value.wrappedValue.lowercased() == hex ? 2 : 0).padding(-3))
                        .contentShape(Circle()).onTapGesture { value.wrappedValue = hex; Sound.click() }
                }
            }
            .padding(8).background(box(changed))
        }
    }

    private func textBox(_ prompt: String, _ value: Binding<String>, _ changed: Bool) -> some View {
        TextField(prompt, text: value, axis: .vertical).textFieldStyle(.plain).font(Skin.sans(12)).lineLimit(1...3)
            .padding(8).background(box(changed))
    }

    private func box(_ changed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8).fill(changed ? Skin.amber.opacity(0.1) : Skin.ink.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(changed ? Skin.amber : Skin.ink.opacity(0.1)))
    }
}

private struct ColumnsHeight: PreferenceKey {
    static let defaultValue = 0.0
    static func reduce(value: inout Double, nextValue: () -> Double) { value = max(value, nextValue()) }
}

private extension View {
    /// A column rising into place, `index` columns after the first.
    func rise(_ on: Bool, index: Int) -> some View { modifier(Rise(on: on, index: index)) }
}

private struct Rise: ViewModifier {
    let on: Bool
    let index: Int

    func body(content: Content) -> some View {
        let m = Skin.motion
        content.opacity(on ? 1 : 0).offset(y: on ? 0 : Tuning.Manage.columnRise)
            .animation(.spring(response: m.manageResponse, dampingFraction: m.manageDamping)
                .delay(Tuning.Manage.columnDelay + Double(index) * m.manageStagger), value: on)
    }
}

extension ManageOverlay where Extra == EmptyView {
    init(title: String, draft: Binding<ManageDraft>, columns: [ManageColumn], onSave: @escaping (ManageDraft) async -> Bool, onClose: @escaping () -> Void) {
        self.init(title: title, draft: draft, columns: columns, extraTitle: nil, onSave: onSave, onClose: onClose) { EmptyView() }
    }
}
