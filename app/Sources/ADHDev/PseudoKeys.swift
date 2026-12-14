import ADHDevCore
import AppKit

/// The pseudocode view's keys: zm and zr zoom out and in, z1 to z4 jump (File, Sections, Steps, Code; ⌘1–3 are the
/// shell's modes), zM and zR are File and Code as in vim's fold levels, za turns the run at the caret sharp or blurred, zd
/// drops the piece there, zf in visual mode blurs the selected lines as one piece, ze edits the step at the caret and zE
/// the whole function's steps.
@MainActor
extension EditorKeys {
    func bindPseudo() {
        bind("za", "blur or show", hint: .init("za", "blur · show", order: 10)) { $0.model?.perform(.toggleAtCaret) }
        bind("zd", "drop piece", hint: .init("zd", "drop piece", order: 20)) { $0.model?.perform(.removePiece) }
        bind("zm", "zoom out", hint: .init("zm zr", "zoom", order: 30)) { $0.model?.zoomBy(-1) }
        bind("zr", "zoom in") { $0.model?.zoomBy(1) }
        bind("zM", "file zoom") { $0.model?.zoom = .file }
        bind("zR", "code zoom") { $0.model?.zoom = .code }
        for (i, z) in Zoom.allCases.enumerated() { bind("z\(i + 1)", "\(z.label) zoom") { $0.model?.zoom = z } }
        bind("ze", "edit step", hint: .init("ze zE", "edit pseudo", order: 32)) { $0.editStepAtCaret() }
        bind("zE", "edit function") { $0.editItemAtCaret() }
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
