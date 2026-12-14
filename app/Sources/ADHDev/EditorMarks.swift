import ADHDevCore
import SwiftUI

/// One decoration in the gutter, level with a line (0-based). Sources only say what and where; `LineRuler` draws.
struct GutterMark {
    enum Shape {
        /// A full-height bar `width` wide, its left edge `x` from the gutter's left.
        case bar(x: CGFloat, width: CGFloat)
        /// The small ▶ above a line: lines were removed there.
        case wedge(x: CGFloat)
        /// A dot `diameter` wide, its left edge `x` from the gutter's left, centred on the row: wishlang's trigger.
        case dot(x: CGFloat, diameter: CGFloat)
        /// The eye in the first column: slashed while the block under its card is blurred. Clicking it toggles the blur.
        case eye(blurred: Bool)
        /// A glyph in the first column (a problem's ●), over the eye and the caret's ▌; a test's ▶ is over it.
        case badge(String)
        /// An SF Symbol in the first column (the code actions' lightbulb), as `badge`.
        case symbol(String)
    }

    let line: Int
    let shape: Shape
    let color: Color
}

/// A tick on the minimap's right edge, level with `count` lines from `line` (0-based).
struct MinimapTick {
    let line: Int
    var count = 1
    let color: Color
    /// A deleted tick is wider and thinner, between lines.
    var deleted = false
}

/// Something that marks lines: git changes today; who wrote it, blur and wishlang next. A source answers only for what it
/// knows. `WorkbenchModel.markSources` runs them in order: marks and ticks of all of them are drawn, while for a card's
/// edge and for the caret's trailing text the first source with an answer wins (so a later story puts its own source first
/// where it replaces another's, as wishlang replaces blame with the why).
@MainActor protocol MarkSource {
    func gutter(line: Int) -> [GutterMark]
    func ticks() -> [MinimapTick]
    /// The colour of the minimap card covering `lines`; nil leaves it to the next source (the neutral edge at the end).
    func edge(lines: ClosedRange<Int>) -> Color?
    /// Text after the caret line, right-aligned over it: the blame.
    func caretText(line: Int) -> String?
    /// Text at the end of any line, right-aligned in blue: wishlang's `✦ Name`, the names the next cycle will generate.
    func endText(line: Int) -> String?
    /// A tint over the whole row, gutter included (behind the caret line's own tint); the first source with an answer wins.
    func tint(line: Int) -> Color?
}

extension MarkSource {
    func gutter(line: Int) -> [GutterMark] { [] }
    func ticks() -> [MinimapTick] { [] }
    func edge(lines: ClosedRange<Int>) -> Color? { nil }
    func caretText(line: Int) -> String? { nil }
    func endText(line: Int) -> String? { nil }
    func tint(line: Int) -> Color? { nil }
}

/// ␣h: a 2 pt stripe between the eye and the line number, blue where Claude wrote the line and green where you did, and a
/// faint blue tint across the rows Claude wrote. A wishlang project's own marks will take the gutter instead (story 9).
struct WhoMarks: MarkSource {
    let provenance: Provenance?
    typealias T = Tuning.Marks

    func gutter(line: Int) -> [GutterMark] {
        guard let who = provenance?.who(line: line + 1) else { return [] }
        return [GutterMark(line: line, shape: .bar(x: T.whoX, width: T.whoW), color: who == .claude ? Skin.blue : Skin.green.opacity(T.youOpacity))]
    }

    func tint(line: Int) -> Color? { provenance?.who(line: line + 1) == .claude ? Skin.blue.opacity(T.claudeTint) : nil }
}

/// Added and modified lines against HEAD as bars, removed text as a wedge, and who last wrote the caret line.
struct ChangeMarks: MarkSource {
    let changes: LineChanges?
    typealias T = Tuning.Marks

    private func color(_ kind: LineChanges.Kind) -> Color { kind == .added ? Skin.green : Skin.amber }

    func gutter(line: Int) -> [GutterMark] {
        guard let changes else { return [] }
        var out: [GutterMark] = []
        if let kind = changes.kind(of: line) { out.append(GutterMark(line: line, shape: .bar(x: T.changeBarX, width: T.changeBarW), color: color(kind))) }
        if changes.deleted.contains(line) { out.append(GutterMark(line: line, shape: .wedge(x: T.changeBarX - 2), color: Skin.red)) }
        return out
    }

    func ticks() -> [MinimapTick] {
        guard let changes else { return [] }
        return Minimap.runs(changes.added.sorted()).map { MinimapTick(line: $0.start, count: $0.count, color: color(.added)) }
            + Minimap.runs(changes.modified.sorted()).map { MinimapTick(line: $0.start, count: $0.count, color: color(.modified)) }
            + changes.deleted.sorted().map { MinimapTick(line: $0, color: Skin.red, deleted: true) }
    }

    func edge(lines: ClosedRange<Int>) -> Color? {
        switch Minimap.edge(of: lines, changes: changes) {
        case .added: Skin.green
        case .modified: Skin.amber
        case .unchanged: nil
        }
    }

    func caretText(line: Int) -> String? { changes?.blameText(line: line) }
}

/// What the ticket says about the open file's items: the ones that matter to it (★, the rest dimmed) and its own
/// descriptions, which replace the doc comment. Nothing fills it yet; the Plan story will.
struct TaskItems: Decodable, Equatable {
    var file = ""
    var related: Set<String> = []
    var notes: [String: String] = [:]
}
