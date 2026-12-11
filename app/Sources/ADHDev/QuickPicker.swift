import ADHDevCore
import SwiftUI

/// ⌘K: one field that fuzzy-finds screens, fights, open tasks, clients and active days, and jumps there. Its keys
/// (arrows, ⌃n/⌃p/⌃j/⌃k, ⏎, esc) come through `Keys`, which posts them to `Navigator.list`.
struct QuickPicker: View {
    @Environment(\.skin) private var skin
    @Environment(Navigator.self) private var nav
    @Environment(BoardStore.self) private var store
    @Environment(FightStore.self) private var fights
    @State private var query = ""
    @State private var selected: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            if nav.picking {
                skin.ink.shade.opacity(0.5).ignoresSafeArea().onTapGesture { nav.picking = false }
                card.transition(.scale(scale: 0.97, anchor: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.12), value: nav.picking)
        .onChange(of: nav.picking) { _, on in
            if on { query = ""; selected = nil; focused = true }
        }
    }

    private var card: some View {
        let results = Array(Picker.rank(query, corpus).prefix(Tuning.Keys.pickerRows))
        let current = selected.flatMap { s in results.first { $0.id == s } } ?? results.first
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").opacity(skin.dim(0.5))
                TextField("Jump to a task, client, day or screen…", text: $query)
                    .textFieldStyle(.plain).font(skin.font(.body, 16)).focused($focused)
                Text("esc").font(skin.font(.label, 10, .heavy)).opacity(skin.dim(0.4))
            }
            .padding(16)
            Divider().overlay(skin.ink.ink.opacity(0.1))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if results.isEmpty {
                            Text("No match").font(skin.font(.label, 12)).opacity(skin.dim(0.5)).padding(.vertical, 24)
                        }
                        ForEach(results) { it in
                            row(it, on: it.id == current?.id).id(it.id)
                                .onTapGesture { go(it) }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: nav.listCommand) { _, c in
                    switch c.action {
                    case .move(let m):
                        selected = ListNav.apply(m, from: current?.id, in: results.map(\.id))
                        if let s = selected { proxy.scrollTo(s) }
                    case .open:
                        if let current { go(current) }
                    default: break
                    }
                }
                .onChange(of: query) { selected = nil }
            }
            .frame(maxHeight: 420)
        }
        .frame(width: 640)
        .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.bg)
            .overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(skin.ink.ink.opacity(0.15))))
        .shadow(color: skin.ink.shade.opacity(0.6), radius: 30, y: 10)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 90)
    }

    private func row(_ it: PickerItem, on: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol(it.kind)).foregroundColor(color(it)).frame(width: 18)
            Text(it.title).font(skin.font(.body, 13, on ? .semibold : .regular)).lineLimit(1)
            Spacer()
            Text(it.subtitle).font(skin.font(.label, 10)).opacity(skin.dim(0.5)).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(on ? skin.ink.primary.opacity(0.15) : .clear))
        .contentShape(Rectangle())
    }

    private var corpus: [PickerItem] {
        let bosses = fights.fights.map { f in (id: f.id, title: f.keys.map { fights.boss($0)?.boss.title ?? $0 }.joined(separator: ", ")) }
        return Picker.items(board: store.board, now: store.nowSections, activeDays: store.charts?.activeDays ?? [], fights: bosses)
    }

    private func go(_ it: PickerItem) {
        nav.picking = false
        Sound.press()
        switch it.target {
        case .task(let ref): nav.go(.task(ref))
        case .client(let name): nav.go(.client(name))
        case .day(let d): nav.go(.day(d))
        case .fight(let id): nav.go(.battle(id))
        case .screen(let name):
            switch name {
            case "focus": nav.go(.focus)
            case "now": nav.go(.now)
            case "tickets": nav.go(.tickets)
            case "prep": nav.go(.prep)
            case "history": nav.go(.history)
            case "settings": nav.go(.settings)
            case "today": nav.go(.day(store.charts?.today ?? store.board?.today ?? ""))
            default: nav.go(.home)
            }
        }
    }

    private func symbol(_ k: PickerItem.Kind) -> String {
        switch k {
        case .screen: "square.grid.2x2"
        case .fight: "bolt.fill"
        case .task: "circle"
        case .client: "person.2.fill"
        case .day: "calendar"
        }
    }

    private func color(_ it: PickerItem) -> Color {
        switch it.kind {
        case .fight: skin.ink.danger
        case .day: skin.ink.good
        case .screen: skin.ink.primary
        case .client: skin.account(store.hex(account: { if case .client(let n) = it.target { n } else { "" } }()))
        case .task: skin.ink.ink.opacity(skin.dim(0.6))
        }
    }
}
