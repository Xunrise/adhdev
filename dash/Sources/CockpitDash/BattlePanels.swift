import DashCore
import SwiftUI

private typealias B = Tuning.Battle

/// The target's ticket as a quest: title, the description with its list lines as objectives, linked context.
struct QuestLog: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let key: String
    @State private var t: TicketDetail?

    var body: some View {
        let lines = QuestBody.parse(t?.body ?? "")
        let goals = lines.filter { if case .objective = $0 { true } else { false } }
        let done = goals.filter { if case .objective(_, true) = $0 { true } else { false } }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(skin.wording.quest).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.boss)
                Text(key).font(skin.font(.code, 10, .heavy)).opacity(0.6)
                if let p = t?.priority { Text("P\(p)").font(skin.font(.label, 9, .heavy)).foregroundColor(skin.priority(p)) }
                Spacer()
                if let pr = t?.project { Text("◆ \(pr)").font(skin.font(.label, 9)).opacity(0.5).lineLimit(1) }
            }
            Text(t?.title ?? "…").font(skin.font(.title, 17, .black)).fixedSize(horizontal: false, vertical: true)
            if !goals.isEmpty {
                HStack(spacing: 6) {
                    Text(skin.wording.objectives).font(skin.font(.label, 9, .heavy)).textCase(skin.caps).opacity(0.5)
                    Text("\(done)/\(goals.count)").font(skin.font(.label, 9, .heavy)).foregroundColor(skin.ink.good)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if lines.isEmpty { Text("No description. Ask Claude what it's going after.").font(skin.font(.body, 11)).opacity(0.45) }
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        switch l {
                        case let .objective(s, d):
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: d ? "checkmark.square.fill" : "square").foregroundColor(d ? skin.ink.good : skin.ink.boss)
                                Text(.init(s)).font(skin.font(.body, 12)).strikethrough(d).opacity(d ? 0.5 : 1)
                            }
                        case let .text(s):
                            Text(.init(s)).font(skin.font(.body, 12)).opacity(0.8)
                        }
                    }
                    if let links = t?.links, !links.isEmpty {
                        Text("Context").font(skin.font(.label, 9, .heavy)).textCase(skin.caps).opacity(0.5).padding(.top, 4)
                        ForEach(links, id: \.self) { l in
                            Text("▸ " + (l.title ?? l.ref ?? "link")).font(skin.font(.body, 11)).foregroundColor(skin.ink.primary.opacity(0.8)).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.shade.opacity(0.78))
            .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.boss.opacity(0.45), lineWidth: 1.5)))
        .glow(skin.ink.boss.opacity(0.25), 14)
        .onAppear { Sound.click() }
        // The ticket changes rarely mid-fight: reload when the board does.
        .task(id: store.board?.rev) { t = await store.ticket(key) }
    }
}

/// Everything that happened in this fight, all bosses merged by time: your volleys, Claude's typed lines,
/// tool calls, permission asks and answers, turn ends. The filter and the text size are remembered.
struct CombatLogPanel: View {
    @Environment(\.skin) private var skin
    @Environment(FightStore.self) private var fights
    let keys: [String]
    let target: String?
    @AppStorage("combatLogSize") private var size = B.logSizeDefault
    @AppStorage("combatLogTargetOnly") private var targetOnly = false

    var body: some View {
        let logs = keys.map { (key: $0, log: fights.session($0)?.view?.log ?? []) }
        let rows = CombatLog.merge(logs, filter: targetOnly ? target.map { .target($0) } ?? .all : .all)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(skin.wording.combatLog).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.boss)
                Spacer()
                Chip(label: skin.wording.logAll, on: !targetOnly, color: skin.ink.primary) { targetOnly = false }
                Chip(label: target ?? "Target", on: targetOnly, color: skin.ink.primary) { targetOnly = true }
                Chip(label: "A−", on: false, color: skin.ink.muted) { size = max(B.logSizeMin, size - 1) }
                Chip(label: "A+", on: false, color: skin.ink.muted) { size = min(B.logSizeMax, size + 1) }
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in row(r, multi: keys.count > 1).id(i) }
                    }
                    .font(skin.font(.label, size))
                }
                .onAppear { sv.scrollTo(rows.count - 1, anchor: .bottom) }
                .onChange(of: rows.count) { _, n in withAnimation { sv.scrollTo(n - 1, anchor: .bottom) } }
            }
        }
        .padding(12)
        .frame(width: 300 + size * 9, height: 220 + size * 9, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.shade.opacity(0.78))
            .overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.ink.opacity(0.15))))
    }

    private func row(_ r: CombatLog.Row, multi: Bool) -> some View {
        let (icon, tone) = CombatLog.look(r.entry.role)
        let color = skin.log(tone)
        let quiet = r.entry.role == "status" || r.entry.role == "turn"
        let text = r.entry.role == "turn" ? "turn over" + ((r.entry.text ?? "").isEmpty ? "" : " · \(r.entry.text ?? "")") : (r.entry.text ?? "")
        return HStack(alignment: .top, spacing: 6) {
            Text(r.time?.formatted(.dateTime.hour().minute().second()) ?? "").opacity(0.35)
            Text(icon).foregroundColor(color).frame(width: 12)
            if multi { Text(r.key).opacity(0.5) }
            Text(text).foregroundColor(color.opacity(quiet ? 0.7 : 1)).lineLimit(r.entry.role == "say" || r.entry.role == "user" ? 3 : 1)
        }
    }
}
