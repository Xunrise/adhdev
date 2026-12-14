import ADHDevCore
import SwiftUI

/// wishlang writing on the open buffer: what the session knows, put on the buffer's current lines. The pure rules (marks, why,
/// views, stops, notes) are `WishFile`, `WishView` and `WishNotes` in ADHDevCore; this wires them to the editor.
extension WorkbenchModel {
    /// The state, the cycle, the view or the text changed: the buffer's `WishFile` and the veils are built again.
    func rebuildWish() {
        wishFile = wish.active && !openPath.isEmpty ? WishFile(state: wish.state, cycle: wish.cycle, path: openPath, lines: lines) : nil
        refreshVeils()
    }

    /// Where `{` and `}` stop under a view; nil without one (the top-level items, as before).
    var wishStops: [Int]? {
        guard let f = wishFile, wish.view != .all, projection == nil else { return nil }
        return f.stops(items: items, view: wish.view)
    }

    /// A line the pointer can tell a story about: one with a mark, or with names the next cycle will generate.
    func wishTells(_ line: Int) -> WishFile? {
        guard let f = wishFile, f.mark(line) != .yours || f.state.pending[line] != nil else { return nil }
        return f
    }

    /// The pointer is on a line's mark (nil: it left).
    func wishHover(line: Int?) {
        guard let line, let f = wishTells(line) else { wish.pointer(on: nil); return }
        wish.pointer(on: f.anchor(of: line))
    }

    /// A click on a line's mark pins its block's note, or lets it go.
    func wishPin(line: Int) {
        guard let f = wishTells(line) else { return }
        wish.togglePin(anchor: f.anchor(of: line))
    }

    /// The notes beside the editor: what to say and where it sits (a line).
    var wishNotes: [(shown: WishNotes.Shown, text: String)] {
        guard let f = wishFile, projection == nil else { return [] }
        return wish.notes.map { ($0, f.detail($0.anchor, unsaved: dirty)) }
    }

    /// The header's words: the running cycle, or the last one, and the view.
    var wishStatus: (progress: String?, last: String?, view: String)? {
        guard wish.active else { return nil }
        return (wish.progress, wish.cycle?.title, wish.view.label)
    }
}

/// One quiet mark per line, the why at the caret, `✦ names` still to generate, and the minimap's edges, in wishlang's colours.
struct WishMarks: MarkSource {
    let file: WishFile?
    /// `wish/fileState` has answered: until then nothing is known about the buffer.
    let loaded: Bool
    typealias T = Tuning.Wish

    func gutter(line: Int) -> [GutterMark] {
        guard let file else { return [] }
        switch file.mark(line) {
        case .yours: return []
        case .trigger: return [GutterMark(line: line, shape: .dot(x: T.dotX, diameter: T.dot), color: Skin.amber)]
        case .generated: return [stripe(line, Skin.blue.opacity(T.generatedAlpha))]
        case .fresh: return [stripe(line, Skin.blue.opacity(T.freshAlpha))]
        case .prototype: return [stripe(line, Skin.amber.opacity(T.prototypeAlpha))]
        }
    }

    private func stripe(_ line: Int, _ c: Color) -> GutterMark { GutterMark(line: line, shape: .bar(x: T.stripeX, width: T.stripeW), color: c) }

    func edge(lines: ClosedRange<Int>) -> Color? {
        guard let file else { return nil }
        switch file.edge(from: lines.lowerBound, to: lines.upperBound) {
        case .prototype: return Skin.amber.opacity(T.prototypeAlpha)
        case .generated: return Skin.blue.opacity(T.generatedAlpha)
        case .yours: return nil
        }
    }

    func caretText(line: Int) -> String? { loaded ? file?.why(line) : nil }

    func endText(line: Int) -> String? { file?.pendingText(line) }
}
