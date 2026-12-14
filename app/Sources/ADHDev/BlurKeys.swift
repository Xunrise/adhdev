import ADHDevCore
import AppKit

/// The blur's keys: za (turn the run at the cursor sharp or blurred), zd (drop the piece there), and zf in visual mode (the
/// selected lines as one piece).
@MainActor
extension EditorKeys {
    func bindBlur() {
        bind("za", "blur or show", hint: .init("za", "blur · show", order: 10)) { $0.model?.perform(.toggleAtCaret) }
        bind("zd", "drop piece", hint: .init("zd", "drop piece", order: 20)) { $0.model?.perform(.removePiece) }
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
}
