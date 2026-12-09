import ADHDevCore
import SwiftUI

/// One post-it, edited in place: Return commits the title or a line, an emptied line goes, an emptied title reverts.
/// `act` runs a `note.*` tool; the canvas will reuse this view.
struct PostItView: View {
    @Environment(\.skin) private var skin
    let note: Note
    let act: (String, NoteArgs) -> Void
    let close: () -> Void
    @State private var title: String
    @State private var newLine = ""
    @FocusState private var titleFocus: Bool

    init(note: Note, act: @escaping (String, NoteArgs) -> Void, close: @escaping () -> Void = {}) {
        self.note = note; self.act = act; self.close = close
        _title = State(initialValue: note.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(note.label).font(skin.font(.label, 9, .heavy)).textCase(skin.caps)
                Spacer()
                if note.pinned { Circle().fill(skin.ink.danger).frame(width: 10, height: 10).help("Pinned") }
            }
            TextField("What are you after?", text: $title, axis: .vertical).lineLimit(1...6).textFieldStyle(.plain).focused($titleFocus).fixedSize(horizontal: false, vertical: true)
                .font(skin.font(.title, 15, .black))
                .onSubmit { commitTitle() }
            ForEach(note.was, id: \.self) { Text($0).font(skin.font(.body, 11)).strikethrough().opacity(0.55) }
            ForEach(Array(note.lines.enumerated()), id: \.offset) { i, l in
                LineRow(line: l) { act("note.update", NoteArgs(id: note.id, lines: NoteEdit.commitLine(note.lines, i, $0))) }
                    .id("\(i)-\(l.text)")
            }
            HStack(spacing: 6) {
                Text("+").font(skin.font(.label, 12, .heavy)).opacity(0.6)
                TextField("line", text: $newLine).textFieldStyle(.plain).font(skin.font(.body, 12))
                    .onSubmit { act("note.update", NoteArgs(id: note.id, lines: NoteEdit.addLine(note.lines, newLine))); newLine = "" }
            }
            HStack(spacing: 12) {
                if note.suggested {
                    button("Pin") { act("note.pin", NoteArgs(id: note.id, pinned: true)) }
                    button("Dismiss") { act("note.dismiss", NoteArgs(id: note.id)); close() }
                } else {
                    button(note.pinned ? "Unpin" : "Pin") { act("note.pin", NoteArgs(id: note.id, pinned: !note.pinned)) }
                    button(note.away ? "Bring back" : "Put away") { act("note.away", NoteArgs(id: note.id, away: !note.away)) }
                }
            }
        }
        .foregroundColor(skin.ink.postitInk)
        .padding(14).frame(width: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(4)).fill(skin.ink.postit)
            .overlay(RoundedRectangle(cornerRadius: skin.r(4)).strokeBorder(skin.ink.postitInk.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: note.suggested ? [4, 3] : []))))
        .opacity(note.suggested || note.away ? 0.65 : 1)
        // a popover is its own window: focus lands only after it is up
        .task { if note.title.isEmpty { try? await Task.sleep(for: .milliseconds(150)); titleFocus = true } }
        .onDisappear {
            switch NoteEdit.close(draft: title, stored: note.title) {
            case .commit(let t): act("note.update", NoteArgs(id: note.id, title: t))
            case .dismiss: act("note.dismiss", NoteArgs(id: note.id))
            case .keep: break
            }
        }
        .onChange(of: note.title) { _, t in title = t }
    }

    private func commitTitle() {
        if let t = NoteEdit.commitTitle(old: note.title, new: title) { act("note.update", NoteArgs(id: note.id, title: t)) } else { title = note.title }
    }

    private func button(_ s: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(s).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).underline() }.buttonStyle(.plain)
    }
}

private struct LineRow: View {
    @Environment(\.skin) private var skin
    let line: Note.Line
    let commit: (String) -> Void
    @State private var text: String

    init(line: Note.Line, commit: @escaping (String) -> Void) {
        self.line = line; self.commit = commit
        _text = State(initialValue: line.text)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(line.glyph).font(skin.font(.label, 12, .heavy)).frame(width: 12)
            TextField("", text: $text).textFieldStyle(.plain).font(skin.font(.body, 12)).onSubmit { commit(text) }
        }
    }
}

/// Pinned, not-away notes as small tabs under the chat header: a red dot and the title, nothing else.
struct NoteRail: View {
    @Environment(\.skin) private var skin
    let notes: [Note]
    @Binding var open: Int?
    let post: (Note) -> AnyView

    var body: some View {
        let tabs = notes.filter { $0.pinned && !$0.away }
        if !tabs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tabs) { n in
                        Button { open = n.id } label: {
                            HStack(spacing: 5) {
                                Circle().fill(skin.ink.danger).frame(width: 6, height: 6)
                                Text(n.title.isEmpty ? "New note" : n.title).font(skin.font(.body, 11, .semibold)).lineLimit(1).truncationMode(.tail)
                            }
                            .frame(maxWidth: 220)
                            .foregroundColor(skin.ink.postitInk)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: skin.r(4)).fill(skin.ink.postit))
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: Binding(get: { open == n.id }, set: { if !$0 && open == n.id { open = nil } }), arrowEdge: .bottom) { post(n) }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
    }
}

/// Under the change card of the turn that suggested a note: its title and a Pin it button. Ignoring it does nothing.
struct PinItRow: View {
    @Environment(\.skin) private var skin
    let note: Note
    let pin: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("“\(note.title)”").font(skin.font(.body, 12)).lineLimit(2)
            Spacer(minLength: 8)
            if note.pinned {
                Text("Pinned").font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(0.6)
            } else {
                Button(action: pin) { Text("Pin it").font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.primary) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).strokeBorder(skin.ink.ink.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .frame(maxWidth: 520, alignment: .leading)
    }
}
