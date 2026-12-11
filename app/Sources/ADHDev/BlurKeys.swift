import ADHDevCore
import AppKit

/// The blur's keys: za (the block at the cursor), zd (drop the piece there), zR and zM (all sharp, back to summaries), and zf
/// in visual mode (the selected lines as one piece). Only one of zR and zM shows on the hint bar, the one that does something.
@MainActor
extension EditorKeys {
    func bindBlur(allSharp: Bool) {
        bind("za", "unblur", hint: .init("za", "unblur", order: 10)) { $0.model?.perform(.toggleAtCaret) }
        bind("zd", "drop piece", hint: .init("zd", "drop piece", order: 20)) { $0.model?.perform(.removePiece) }
        bind("zR", "all sharp", hint: allSharp ? nil : .init("zR", "all sharp", order: 30)) { $0.model?.perform(.showAll) }
        bind("zM", "summaries", hint: allSharp ? .init("zM", "summaries", order: 30) : nil) { $0.model?.perform(.hideAll) }
        bind("zf", "blur as one piece", visualHint: .init("zf", "blur as one piece", order: 20)) { $0.blurSelection() }
    }
}

extension CodeTextView {
    /// zf, the pill, and the right-click entry: the selected lines become one piece, and the cursor steps below them so the
    /// piece shows blurred at once.
    func blurSelection() {
        guard let r = visualLines, let model else { return }
        model.perform(.blurAsOne(r))
        finishVisual()
        go(toLine: r.upperBound + 1)
    }

    /// The veils the editor shows blurred, for the overlay to lay out again when the text view is resized.
    var shownVeils: [Veil] { model.map { $0.projection == nil && !$0.veilState.all ? $0.blurredVeils : [] } ?? [] }
}
