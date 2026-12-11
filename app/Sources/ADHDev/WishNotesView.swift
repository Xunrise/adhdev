import ADHDevCore
import SwiftUI

/// The notes of wishlang blocks in the empty margin left of the editor, each level with its block's first line and scrolling
/// with the code, a tall one pushing the next down. The hovered note lingers after the pointer left its mark; a click pins it,
/// and a click on a pinned one lets it go.
struct WishNotesView: View {
    let model: WorkbenchModel
    /// Where the code starts below the top of this column: the editor's header.
    let top: CGFloat
    typealias T = Tuning.Wish

    var body: some View {
        let notes = model.wishNotes
        if !notes.isEmpty {
            NotesLayout(offset: CGFloat(model.viewport.offset), top: top) {
                ForEach(notes, id: \.shown.anchor) { n in
                    note(n.shown, n.text).layoutValue(key: NoteAnchor.self, value: n.shown.anchor)
                }
            }
            .clipped()
        }
    }

    private func note(_ shown: WishNotes.Shown, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if shown.pinned {
                HStack(spacing: 4) {
                    Image(systemName: "pin.fill").font(Skin.sans(9))
                    Text("click to unpin")
                }
                .font(Skin.caption).foregroundStyle(Skin.faint)
            }
            Text(LocalizedStringKey(text)).font(Skin.sans(T.noteFontSize)).foregroundStyle(shown.pinned ? Skin.ink : Skin.soft)
                .lineSpacing(T.noteLineSpacing).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: T.noteWidth, alignment: .leading)
        .padding(.horizontal, T.noteInsetH).padding(.vertical, T.noteInsetV)
        .overlay(alignment: .trailing) {
            Rectangle().fill(shown.pinned ? Skin.blue.opacity(T.notePinnedAlpha) : Skin.line).frame(width: shown.pinned ? T.notePinnedEdge : T.noteEdge)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.wish.togglePin(anchor: shown.anchor) }
        // The pointer on the note itself keeps it: it takes longer than the linger to get from the mark to its text otherwise.
        .onHover { model.wish.pointer(on: $0 ? shown.anchor : nil) }
    }
}

private struct NoteAnchor: LayoutValueKey { static let defaultValue = 0 }

/// Places each note against the column's right edge, level with its line, and never on top of the one above it.
private struct NotesLayout: Layout {
    let offset: CGFloat
    let top: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ordered = subviews.sorted { $0[NoteAnchor.self] < $1[NoteAnchor.self] }
        let sizes = ordered.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
        let wanted = ordered.map { Double(top + CGFloat($0[NoteAnchor.self]) * Skin.codeLineH - offset) }
        let tops = WishNotes.place(wanted: wanted, heights: sizes.map { Double($0.height) }, gap: Tuning.Wish.noteGap)
        for (s, (size, y)) in zip(ordered, zip(sizes, tops)) {
            s.place(at: CGPoint(x: bounds.maxX - size.width, y: bounds.minY + CGFloat(y)), proposal: ProposedViewSize(size))
        }
    }
}
