import DashCore
import SwiftUI

private typealias B = Tuning.Battle

private extension CombatLog.Tone {
    var color: Color {
        switch self {
        case .cyan: .cyan
        case .white: .white
        case .orange: CrabArt.orange
        case .grey: Color(white: 0.55)
        case .amber: Neon.amber
        case .red: Neon.red
        case .green: .green
        }
    }
}

/// The target's ticket as a quest: title, the description with its list lines as objectives, linked context.
struct QuestLog: View {
    @Environment(BoardStore.self) private var store
    let key: String
    @State private var t: TicketDetail?

    var body: some View {
        let lines = QuestBody.parse(t?.body ?? "")
        let goals = lines.filter { if case .objective = $0 { true } else { false } }
        let done = goals.filter { if case .objective(_, true) = $0 { true } else { false } }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("📜 QUEST").font(.system(size: 10, weight: .heavy, design: .monospaced)).foregroundColor(CrabArt.orange)
                Text(key).font(.system(size: 10, weight: .heavy, design: .monospaced)).opacity(0.6)
                if let p = t?.priority { Text("P\(p)").font(.system(size: 9, weight: .heavy, design: .monospaced)).foregroundColor([Neon.red, .orange, .cyan, .gray][min(3, max(0, p))]) }
                Spacer()
                if let pr = t?.project { Text("◆ \(pr)").font(.system(size: 9, design: .monospaced)).opacity(0.5).lineLimit(1) }
            }
            Text(t?.title ?? "…").font(.system(size: 17, weight: .black)).fixedSize(horizontal: false, vertical: true)
            if !goals.isEmpty {
                HStack(spacing: 6) {
                    Text("OBJECTIVES").font(.system(size: 9, weight: .heavy, design: .monospaced)).opacity(0.5)
                    Text("\(done)/\(goals.count)").font(.system(size: 9, weight: .heavy, design: .monospaced)).foregroundColor(.green)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if lines.isEmpty { Text("No description. Ask Claude what it's going after.").font(.system(size: 11)).opacity(0.45) }
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        switch l {
                        case let .objective(s, d):
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: d ? "checkmark.square.fill" : "square").foregroundColor(d ? .green : CrabArt.orange)
                                Text(.init(s)).font(.system(size: 12)).strikethrough(d).opacity(d ? 0.5 : 1)
                            }
                        case let .text(s):
                            Text(.init(s)).font(.system(size: 12)).opacity(0.8)
                        }
                    }
                    if let links = t?.links, !links.isEmpty {
                        Text("CONTEXT").font(.system(size: 9, weight: .heavy, design: .monospaced)).opacity(0.5).padding(.top, 4)
                        ForEach(links, id: \.self) { l in
                            Text("▸ " + (l.title ?? l.ref ?? "link")).font(.system(size: 11)).foregroundColor(.cyan.opacity(0.8)).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.78))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(CrabArt.orange.opacity(0.45), lineWidth: 1.5)))
        .shadow(color: CrabArt.orange.opacity(0.25), radius: 14)
        .onAppear { Sound.click() }
        // The ticket changes rarely mid-fight: reload when the board does.
        .task(id: store.board?.rev) { t = await store.ticket(key) }
    }
}

/// Everything that happened in this fight, all bosses merged by time: your volleys, Claude's typed lines,
/// tool calls, permission asks and answers, turn ends. The filter and the text size are remembered.
struct CombatLogPanel: View {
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
                Text("⚔ COMBAT LOG").font(.system(size: 10, weight: .heavy, design: .monospaced)).foregroundColor(CrabArt.orange)
                Spacer()
                Chip(label: "ALL", on: !targetOnly, color: .cyan) { targetOnly = false }
                Chip(label: target ?? "TARGET", on: targetOnly, color: .cyan) { targetOnly = true }
                Chip(label: "A−", on: false, color: .gray) { size = max(B.logSizeMin, size - 1) }
                Chip(label: "A+", on: false, color: .gray) { size = min(B.logSizeMax, size + 1) }
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in row(r, multi: keys.count > 1).id(i) }
                    }
                    .font(.system(size: size, design: .monospaced))
                }
                .onAppear { sv.scrollTo(rows.count - 1, anchor: .bottom) }
                .onChange(of: rows.count) { _, n in withAnimation { sv.scrollTo(n - 1, anchor: .bottom) } }
            }
        }
        .padding(12)
        .frame(width: 300 + size * 9, height: 220 + size * 9, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.78))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15))))
    }

    private func row(_ r: CombatLog.Row, multi: Bool) -> some View {
        let (icon, tone) = CombatLog.look(r.entry.role)
        let color = tone.color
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
