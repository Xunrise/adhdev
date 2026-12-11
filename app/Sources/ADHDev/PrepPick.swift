import ADHDevCore
import SwiftUI

enum PrepFocus: Hashable { case search, keys }

/// Column 1: any open task, grouped by account and project, searchable and filterable. A Secretary item is
/// mirrored into the chosen project when picked.
struct PrepPickColumn: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let groups: [PrepPick.Group]
    let project: String
    @Binding var query: String
    @Binding var account: String?
    @Binding var lateOnly: Bool
    @Binding var selected: String?
    var focus: FocusState<PrepFocus?>.Binding
    let onStep: (Int) -> Void
    let onAdd: (Entry) -> Void
    let onLook: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(skin.wording.pickBosses).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.55))
            search
            chips
            if project.isEmpty, groups.contains(where: { $0.entries.contains { $0.item.ticket == nil } }) {
                Text("Pick a project (middle column) to add external items: they are mirrored into it.").font(skin.font(.label, 10)).foregroundColor(skin.ink.warn)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    if groups.isEmpty { Text("Nothing to pick").font(skin.font(.label, 11, .heavy)).textCase(skin.caps).opacity(skin.dim(0.35)).padding(.vertical, 20) }
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(groups) { g in
                            let color = skin.account(store.hex(account: g.account))
                            Text(g.title).font(skin.font(.label, 10, .heavy)).foregroundColor(color).padding(.top, 8)
                            ForEach(g.entries) { row($0, color: color) }
                        }
                    }
                }
                .onChange(of: selected) { _, r in if let r { withAnimation { proxy.scrollTo(r) } } }
            }
            Text("↑↓ · ⏎ \(skin.wording.addToLineup.lowercased()) · ⎵ look · / search").font(skin.font(.label, 9)).opacity(skin.dim(0.4)).lineLimit(1)
        }
        .padding(16)
        .frame(minWidth: 250, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.ink.opacity(0.035)).overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(skin.ink.ink.opacity(0.07))))
    }

    private var search: some View {
        TextField("Search open tasks…", text: $query).textFieldStyle(.plain)
            .focused(focus, equals: .search)
            .onKeyPress(.downArrow) { onStep(1); return .handled }
            .onKeyPress(.upArrow) { onStep(-1); return .handled }
            .onKeyPress(.escape) { focus.wrappedValue = .keys; return .handled }
            .onSubmit {
                if let e = PrepPick.flat(groups).first(where: { $0.item.ref == selected }) ?? PrepPick.flat(groups).first { onAdd(e) }
            }
            .padding(8).background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.06)))
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Chip(label: skin.wording.allChip, on: account == nil, color: skin.ink.primary) { account = nil }
                ForEach(PrepPick.accounts(board: store.board), id: \.self) { a in
                    Chip(label: a, on: account == a, color: skin.account(store.hex(account: a))) { account = account == a ? nil : a }
                }
                Chip(label: skin.wording.lateOnly, on: lateOnly, color: skin.ink.danger) { lateOnly.toggle() }
            }
        }
    }

    private func row(_ e: Entry, color: Color) -> some View {
        let it = e.item, external = it.ticket == nil, on = selected == it.ref
        let blocked = external && project.isEmpty
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: skin.r(2)).fill(color).frame(width: 3).frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(it.title).font(skin.font(.body, 12, .medium)).lineLimit(2)
                HStack(spacing: 6) {
                    if let t = it.ticket { Text(t).font(skin.font(.code, 9, .heavy)).foregroundColor(skin.ink.heat) }
                    if let d = it.due { Text("due \(d)").foregroundColor(it.overdue ? skin.ink.danger : skin.ink.ink.opacity(skin.dim(0.5))).fixedSize() }
                }
                .font(skin.font(.label, 9))
                if external { Text(skin.wording.mirrorNote).font(skin.font(.label, 9)).opacity(skin.dim(0.5)).lineLimit(2) }
            }
            Spacer(minLength: 4)
            Chip(label: skin.wording.addToLineup, on: false, color: skin.ink.primary) { onAdd(e) }.allowsHitTesting(!blocked)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(on ? color.opacity(0.16) : skin.ink.ink.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(color.opacity(on ? 0.7 : 0))))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { selected = it.ref; onLook(it.ref) }
        .onTapGesture { selected = it.ref; focus.wrappedValue = .keys }
        .opacity(blocked ? 0.45 : 1)
        .id(it.ref)
    }
}
