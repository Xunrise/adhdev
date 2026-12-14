import ADHDevCore
import SwiftUI

/// The left column: the target's title, a three-line description, the way into the full ticket and the objectives.
struct BattleSide: View {
    let key: String?
    let ticket: TicketInfo?
    let openTicket: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = ticket, t.detail.key == key {
                let d = t.detail
                HStack(spacing: 8) {
                    Text(d.key).font(Skin.mono(10, .heavy)).foregroundColor(Skin.amber)
                    Text("P\(d.priority)").font(Skin.sans(9, .heavy)).foregroundColor(Skin.priority(d.priority))
                    Spacer()
                    if let p = d.project { Text("◆ \(p)").font(Skin.sans(9)).opacity(0.5).lineLimit(1) }
                }
                Text(d.title).font(Skin.sans(17, .black)).fixedSize(horizontal: false, vertical: true)
                let prose = t.lines.compactMap { l -> String? in if case .text(let s) = l { s } else { nil } }.joined(separator: "\n")
                Text(MD.plain(prose).isEmpty ? "No description." : MD.plain(prose)).font(Skin.sans(12)).opacity(0.75).lineLimit(3)
                Button(action: openTicket) { Text("full ticket ⌘I").font(Skin.sans(11, .heavy)).foregroundColor(Skin.blue) }.buttonStyle(.plain)
                objectives(t)
            } else {
                Text(key ?? "").font(Skin.mono(10, .heavy)).foregroundColor(Skin.amber)
                Text("…").opacity(0.4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.card.opacity(0.78)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Skin.ink.opacity(0.15))))
    }

    @ViewBuilder private func objectives(_ t: TicketInfo) -> some View {
        let goals = t.lines.compactMap { l -> (String, Bool)? in if case .objective(let s, let d) = l { (s, d) } else { nil } }
        if goals.isEmpty {
            Text(Skin.wording.objectivesHint).font(Skin.sans(10)).opacity(0.4).padding(.top, 6)
        } else {
            Text(Skin.wording.objectives).font(Skin.sans(9, .heavy)).textCase(.uppercase).opacity(0.5).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(goals.enumerated()), id: \.offset) { _, g in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: g.1 ? "checkmark.square.fill" : "square").foregroundColor(g.1 ? Skin.green : Skin.amber)
                            Text(.init(g.0)).font(Skin.sans(12)).strikethrough(g.1).opacity(g.1 ? 0.5 : 1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
