import ADHDevCore
import SwiftUI

/// The notes of wishlang blocks, in the margin left of the editor: each level with its block's first line, scrolling with the
/// code, a tall one pushing the next down. A click dismisses a pinned note.
struct WishNotesView: View {
    let model: WorkbenchModel
    @Environment(\.skin) private var skin

    var body: some View {
        let offset = model.viewport.offset
        let visible = model.wish.notes.compactMap { n -> (WishNotes.Shown, WishNote, Double)? in
            guard let y = model.lineY(n.shown.anchor) else { return nil }
            let top = y - offset
            return top > -400 && top < model.viewport.height ? (n.shown, n.note, top) : nil
        }
        NotesLayout {
            ForEach(visible, id: \.0.anchor) { shown, note, top in
                card(shown, note).layoutValue(key: WantedY.self, value: top)
            }
        }
        .frame(width: Tuning.Wish.noteWidth)
        .allowsHitTesting(!visible.isEmpty)
    }

    private func card(_ shown: WishNotes.Shown, _ note: WishNote) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(note.title).font(skin.font(.label, 11, .bold)).foregroundStyle(skin.ink.ink)
            ForEach(Array(note.body.enumerated()), id: \.offset) { _, line in
                Text(line).font(skin.font(.label, 10.5)).foregroundStyle(skin.ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(skin.ink.shade, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(shown.pinned ? skin.ink.primary.opacity(0.6) : skin.ink.ink.opacity(0.12), lineWidth: 1))
        .onTapGesture { if shown.pinned { model.wish.dismiss(anchor: shown.anchor) } else { model.wish.pin(line: shown.anchor) } }
    }
}

private struct WantedY: LayoutValueKey { static let defaultValue = 0.0 }

/// Stacks its children at their wanted tops, pushing one down when the one above is taller than the room it left.
private struct NotesLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? Tuning.Wish.noteWidth, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
        let tops = WishNotes.place(wanted: subviews.map { $0[WantedY.self] }, heights: sizes.map { Double($0.height) }, gap: Tuning.Wish.noteGap)
        for (i, s) in subviews.enumerated() {
            s.place(at: CGPoint(x: bounds.minX, y: bounds.minY + tops[i]), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: sizes[i].height))
        }
    }
}
