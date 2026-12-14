import ADHDevCore
import SwiftUI

/// One margin's lanes beside the editor; `trailing` is the right margin (uses and tests), else the left (callers and the trail).
struct LaneColumn: View {
    let lanes: LaneStore
    let trailing: Bool

    var body: some View {
        if lanes.open {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !trailing {
                        if !lanes.trail.isEmpty {
                            Text((lanes.trail + [lanes.symbol ?? "…"]).joined(separator: " › ")).font(Skin.mono(10.5)).foregroundStyle(Skin.faint)
                                .lineLimit(1).truncationMode(.head)
                        }
                        section("Calls \(lanes.symbol ?? "…")", lanes.cards(.callers))
                        if let s = lanes.status { Text(s).font(Skin.caption).foregroundStyle(Skin.dim) }
                    } else {
                        section("\(lanes.symbol ?? "…") uses", lanes.cards(.uses))
                        if !lanes.externals.isEmpty {
                            Text("also calls " + lanes.externals.joined(separator: " · ")).font(Skin.mono(10.5)).foregroundStyle(Skin.faint)
                        }
                        section("Tests that reach it", lanes.cards(.tests))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: Tuning.Lanes.columnW)
            .opacity(lanes.focused ? 1 : Tuning.Lanes.dimmed)
        }
    }

    @ViewBuilder private func section(_ title: String, _ cards: [Lanes.Card]) -> some View {
        Text("\(title.uppercased()) · \(cards.count)").font(Skin.micro).tracking(1).foregroundStyle(Skin.dim).lineLimit(1).truncationMode(.tail).padding(.top, 6)
        ForEach(cards) { LaneCard(lanes: lanes, card: $0) }
    }
}

/// A card: name and relation, Claude's line and note, the code, and where it is. A click is `↵`.
struct LaneCard: View {
    let lanes: LaneStore
    let card: Lanes.Card

    var body: some View {
        let on = lanes.cursor.selected == card.id, hot = on && lanes.focused
        let note = lanes.notes[card.id]
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(card.name).font(Skin.mono(11.5, .semibold)).foregroundStyle(Skin.ink).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(card.relation).font(Skin.micro).foregroundStyle(Skin.dim).lineLimit(1).layoutPriority(1)
            }
            Text(note?.what ?? "…").foregroundStyle(note == nil ? Skin.faint : Skin.soft).font(Skin.sans(12)).fixedSize(horizontal: false, vertical: true)
            if let t = note?.task {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("◆").font(Skin.sans(8)).foregroundStyle(Skin.amber)
                    Text(t).font(Skin.sans(11.5)).foregroundStyle(Skin.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array((lanes.previews[card.id] ?? []).enumerated()), id: \.offset) { k, text in
                    let line = card.preview.lowerBound + k
                    HStack(spacing: 8) {
                        Text("\(line + 1)").font(Skin.mono(10.5)).foregroundStyle(Skin.faint).frame(width: 30, alignment: .trailing)
                        Text(text).font(Skin.mono(10.5)).lineLimit(1)
                    }
                    .frame(height: 16)
                    .background(card.mark == line ? Skin.blue.opacity(0.12) : .clear)
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Skin.bg, in: RoundedRectangle(cornerRadius: 6))
            Text("\(card.path):\(card.site.line + 1)").font(Skin.micro).foregroundStyle(Skin.faint).lineLimit(1).truncationMode(.head)
        }
        .padding(10)
        .background(hot ? Skin.cardSelected : Skin.card, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(hot ? Skin.blue : on ? Skin.blue.opacity(0.35) : Skin.lineStrong, lineWidth: hot ? 2 : 1))
        .shadow(color: hot ? Skin.blue.opacity(0.35) : Skin.shadow.opacity(0.35), radius: hot ? 14 : 12, y: hot ? 0 : 8)
        .contentShape(Rectangle())
        .onTapGesture { lanes.jump(card) }
    }
}
