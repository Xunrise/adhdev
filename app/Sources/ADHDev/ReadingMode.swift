import ADHDevCore
import SwiftUI

private typealias R = Tuning.Reader

/// Reading mode's body: the history list (grouped by day and round, newest first) and the selected message as an
/// article no wider than `Tuning.Reader.articleMax`.
struct ReadingMode: View {
    @Environment(\.skin) private var skin
    let thread: ThreadModel
    let key: String
    let ui: FightUI
    let answer: (Int, String) -> Void
    let quote: (String) -> Void

    private var selection: ReadingPick? {
        ui.pick ?? (!thread.liveItems.isEmpty ? .live : thread.turns.last.map { .turn($0.id) })
    }

    var body: some View {
        HStack(spacing: 0) {
            history.frame(width: R.historyWidth)
            Divider().opacity(0.3)
            article
        }
    }

    private var history: some View {
        let today = Self.today
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if !thread.liveItems.isEmpty {
                    row(.live, head: "Now", time: nil, snippet: MD.plain(thread.liveItems.last?.message.text ?? ""), asks: thread.liveItems.last?.questions.count ?? 0, prompt: nil)
                }
                ForEach(thread.history) { g in
                    Text(ThreadHistory.dayLabel(g.day, today: today) + (g.round.map { " · round \($0)" } ?? ""))
                        .font(skin.font(.label, 9, .heavy)).textCase(skin.caps).opacity(skin.dim(0.5)).padding(.top, 10).padding(.leading, 8)
                    ForEach(g.entries) { e in
                        row(.turn(e.id), head: skin.cased("Claude"), time: Formatting.timestamp(e.started), snippet: e.snippet, asks: e.questions,
                            prompt: thread.turn(e.id).flatMap { $0.isSeed ? nil : $0.prompt })
                    }
                }
                if thread.more {
                    Text("older turns load in the Thread view").font(skin.font(.label, 9)).opacity(skin.dim(0.4)).padding(8)
                }
            }
            .padding(8)
        }
    }

    private func row(_ pick: ReadingPick, head: String, time: Date?, snippet: String, asks: Int, prompt: String?) -> some View {
        let on = selection == pick
        return Button { ui.pick = pick } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(head).font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.boss)
                    if let time { Text(time.formatted(.dateTime.hour().minute())).font(skin.font(.label, 10)).opacity(skin.dim(0.5)) }
                    if asks > 0 { Text("· \(asks) ?").font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.boss) }
                }
                if let p = prompt, !p.isEmpty {
                    Text("you: " + String(p.prefix(60))).font(skin.font(.body, 10)).foregroundColor(skin.ink.primary).opacity(skin.dim(0.8)).lineLimit(1)
                }
                Text(snippet).font(skin.font(.body, 12)).lineLimit(2).multilineTextAlignment(.leading).opacity(skin.dim(0.9))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(on ? skin.ink.primary.opacity(0.1) : .clear)
                .overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(on ? skin.ink.primary.opacity(0.7) : .clear, lineWidth: 1.5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var article: some View {
        let items: [ReaderItem] = switch selection {
        case .live: thread.liveItems
        case .turn(let id): thread.items.filter { $0.message.turn == id }
        case nil: []
        }
        return ScrollView {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(items) { item in
                        MessageView(item: item, key: key, pinned: nil, answer: answer, quote: quote)
                    }
                    if items.isEmpty { Text("Nothing selected.").font(skin.font(.body, 12)).opacity(skin.dim(0.5)) }
                }
                .frame(maxWidth: R.articleMax, alignment: .leading)
                .padding(.horizontal, 24).padding(.vertical, 16)
                Spacer(minLength: 0)
            }
        }
        .id(selection.map { "\($0)" })
    }

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
}
