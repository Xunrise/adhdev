import ADHDevCore
import SwiftUI

/// An item's due date as a chip ("+ due" when it has none); a click opens the quick options and a date picker.
/// `enabled` is off where the effective mode forbids the change.
struct DueChip: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let due: String?
    let overdue: Bool
    let enabled: Bool
    let onPick: (String?) -> Void
    @State private var open = false

    var body: some View {
        Chip(label: due ?? "+ due", on: false, color: overdue ? skin.ink.danger : due == nil ? skin.ink.muted : skin.ink.primary) { open = true }
            .opacity(enabled ? 1 : 0.4).allowsHitTesting(enabled)
            .help(enabled ? "Change the due date" : "Local tasks only: import it to change its date")
            .popover(isPresented: $open) {
                DuePopover(current: due, today: store.board?.today ?? "") { open = false; onPick($0) }
            }
    }
}

/// Today, +1d, +3d, next Monday, +1w, +1m, a date picker and "no date".
struct DuePopover: View {
    @Environment(\.skin) private var skin
    let current: String?
    let today: String
    let onPick: (String?) -> Void
    @State private var date = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(QuickDue.options(today: today), id: \.label) { o in
                Button { onPick(o.date) } label: {
                    HStack {
                        Text(o.label).font(skin.font(.label, 12, .heavy))
                        Spacer()
                        Text(o.date).font(skin.font(.label, 11)).opacity(skin.dim(0.5))
                    }
                    .padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider()
            DatePicker("", selection: $date, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            HStack {
                NavButton(label: "Set date", cased: false) { onPick(QuickDue.format(date, calendar: .current)) }
                if current != nil { NavButton(label: "No date", cased: false) { onPick(nil) } }
            }
        }
        .padding(12).frame(width: 250)
        .onAppear { date = (current ?? today).isEmpty ? Date() : QuickDue.parse(current ?? today, calendar: .current) ?? Date() }
    }
}
