import AppKit
import ADHDevCore
import SwiftUI

private typealias B = Tuning.Battle

/// One message of the thread: who and when, its parts, the "asks you" box, and Copy / Quote. Yours sit on the right,
/// Claude's on the left. It draws a `ReaderItem`, so nothing is parsed here.
struct MessageView: View {
    let item: ReaderItem
    let key: String
    /// The question number currently pinned above the input, if it belongs to this message.
    var pinned: Int?
    var highlighted = false
    let answer: (Int, String) -> Void
    let quote: (String) -> Void
    /// Starts a branch of the session at this Claude message's turn; nil where branching is not offered.
    var branch: ((Int) -> Void)? = nil
    @State private var hover = false

    var body: some View {
        let m = item.message
        let mine = m.role == .you
        VStack(alignment: mine ? .trailing : .leading, spacing: 6) {
            header(m, mine: mine)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(item.parts.enumerated()), id: \.offset) { _, part in partView(part) }
                if !item.questions.isEmpty { AsksBox(questions: item.questions, pinned: pinned, answer: answer) }
            }
            .padding(mine ? 10 : 0)
            .background(mine ? AnyView(RoundedRectangle(cornerRadius: 10).fill(Skin.blue.opacity(0.12))) : AnyView(EmptyView()))
            .frame(maxWidth: mine ? 340 : .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.blue.opacity(highlighted ? 0.18 : 0)).padding(-6))
        .onHover { hover = $0 }
    }

    private func header(_ m: ThreadMessage, mine: Bool) -> some View {
        let who: String
        let tint: Color
        switch m.role {
        case .you: (who, tint) = ("You", Skin.blue)
        case .briefing: (who, tint) = ("Briefing", Skin.faint)
        case .claude: (who, tint) = ("Claude · \(key)", Skin.amber)
        }
        return HStack(spacing: 8) {
            Text(who).font(Skin.sans(10, .semibold)).textCase(m.role == .claude ? .uppercase : nil).foregroundColor(tint)
            if let t = m.at.flatMap(Formatting.timestamp) { Text(t.formatted(.dateTime.hour().minute())).font(Skin.micro).foregroundStyle(Skin.dim) }
            if m.role == .claude, item.words > 0 { Text("\(item.words) words").font(Skin.micro).foregroundStyle(Skin.dim) }
            if m.live { Text("live").font(Skin.sans(9, .semibold)).foregroundColor(Skin.blue) }
            if !mine {
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    action("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.plainText, forType: .string) }
                    action("Quote") { quote(m.text.isEmpty ? m.plainText : m.text) }
                    if let branch, m.role == .claude, !m.live, let t = m.turn { action("Branch") { branch(t) } }
                }
                .opacity(hover ? 1 : 0)
            }
        }
    }

    private func action(_ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(label).font(Skin.sans(10, .semibold)).foregroundColor(Skin.blue) }.buttonStyle(.plain)
    }

    @ViewBuilder private func partView(_ p: ReaderItem.Part) -> some View {
        switch p {
        case .markdown(let blocks): MarkdownView(blocks: blocks)
        case .ask(let t):
            Text(t).font(Skin.sans(13, .semibold)).foregroundColor(Skin.amber)
        case .note(let kind, let t):
            let c = kind == "error" ? Skin.red : Skin.amber
            HStack(alignment: .top, spacing: 6) {
                Text((kind).uppercased()).font(Skin.sans(9, .semibold))
                Text(t).font(Skin.sans(12))
            }
            .foregroundColor(c)
        case .tools(let n, let titles): ToolRun(count: n, titles: titles)
        }
    }
}

/// "6 tool calls", one line; a click lists them.
private struct ToolRun: View {
    let count: Int
    let titles: [String]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button { open.toggle() } label: {
                Text("⚙ \(count) tool call\(count == 1 ? "" : "s")").font(Skin.sans(10, .semibold)).opacity(0.75)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Skin.ink.opacity(0.07)))
            }
            .buttonStyle(.plain)
            if open { ForEach(Array(titles.enumerated()), id: \.offset) { _, t in Text("· " + t).font(Skin.mono(10)).opacity(0.6).lineLimit(1) } }
        }
    }
}

/// The questions of a message, each with Answer: it pins the question above the input.
struct AsksBox: View {
    let questions: [String]
    let pinned: Int?
    let answer: (Int, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Skin.wording.asksYou).font(Skin.sans(10, .semibold)).textCase(.uppercase).foregroundColor(Skin.amber)
            ForEach(Array(questions.enumerated()), id: \.offset) { i, q in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1).").font(Skin.sans(11, .semibold)).foregroundColor(Skin.amber)
                    Text(q).font(Skin.sans(13)).frame(maxWidth: .infinity, alignment: .leading)
                    Chip(label: "Answer", on: pinned == i + 1, color: Skin.blue) { answer(i + 1, q) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Skin.amber.opacity(0.1)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Skin.amber.opacity(0.4))))
    }
}

/// Parsed markdown: headings, paragraphs, lists, quotes and code.
struct MarkdownView: View {
    let blocks: [RBlock]
    var size: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in block(b) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ b: RBlock) -> some View {
        switch b {
        case .heading(let level, let t):
            Text(t).font(Skin.sans(size + (level == 1 ? 5 : level == 2 ? 3 : 1), .bold)).padding(.top, 4)
        case .paragraph(let t):
            Text(t).font(Skin.sans(size)).lineSpacing(3)
        case .bullets(let items):
            list(items) { _ in "•" }
        case .numbered(let items):
            list(items) { "\($0 + 1)." }
        case .quote(let t):
            HStack(spacing: 8) {
                Rectangle().fill(Skin.ink.opacity(0.3)).frame(width: 3)
                Text(t).font(Skin.sans(size)).opacity(0.75)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let lines, let isDiff):
            CodeBox(lang: lang, lines: lines, isDiff: isDiff)
        }
    }

    private func list(_ items: [AttributedString], marker: @escaping (Int) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                // "[ ] " and "[x] " items (objectives, acceptance criteria) are checkboxes
                let plain = String(t.characters)
                let box = plain.hasPrefix("[ ] ") ? "☐" : plain.hasPrefix("[x] ") || plain.hasPrefix("[X] ") ? "☑" : nil
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(box ?? marker(i)).font(Skin.sans(size - 1, .bold)).foregroundColor(Skin.amber).frame(minWidth: 14, alignment: .trailing)
                    Text(box == nil ? t : AttributedString(t[t.index(t.startIndex, offsetByCharacters: 4)...])).font(Skin.sans(size)).lineSpacing(3)
                }
            }
        }
    }
}

/// A code block in a box: monospaced, diff lines coloured, folded after `codeFoldLines` behind "show N more lines".
struct CodeBox: View {
    let lang: String?
    let lines: [String]
    let isDiff: Bool
    @State private var open = false

    var body: some View {
        let (shown, hidden) = open ? (lines, 0) : MD.fold(lines)
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, l in
                Text(l.isEmpty ? " " : l).font(Skin.mono(11)).foregroundColor(color(l)).frame(maxWidth: .infinity, alignment: .leading)
            }
            if hidden > 0 {
                Button { open = true } label: { Text("show \(hidden) more lines").font(Skin.sans(10, .semibold)).foregroundColor(Skin.blue) }
                    .buttonStyle(.plain).padding(.top, 4)
            } else if open, lines.count > B.codeFoldLines + 1 {
                Button { open = false } label: { Text("fold").font(Skin.sans(10, .semibold)).foregroundColor(Skin.blue) }
                    .buttonStyle(.plain).padding(.top, 4)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Skin.card.opacity(0.55)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Skin.ink.opacity(0.12))))
        .textSelection(.enabled)
    }

    private func color(_ line: String) -> Color {
        guard isDiff else { return Skin.ink.opacity(0.9) }
        switch MD.diffLine(line) {
        case .added: return Skin.green
        case .removed: return Skin.red
        case .hunk: return Skin.blue
        case .context: return Skin.ink.opacity(0.85)
        }
    }
}
