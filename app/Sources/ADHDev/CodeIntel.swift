import ADHDevCore
import AppKit
import Observation
import SwiftUI

/// The language server's features in the editor, over `LSPHub`. Each asks the open file's server only when it said in
/// `initialize` that it can, and does nothing otherwise. Requests that typing or scrolling fire wait for a pause; an answer
/// for a buffer that has moved on is dropped. Nothing here waits on the server on the main thread.
@MainActor @Observable
final class CodeIntel {
    @ObservationIgnored weak var model: WorkbenchModel?

    // MARK: Plumbing

    private func position(_ offset: Int) -> LSP.Position {
        let p = TextLines.position(of: offset, starts: model?.lineStarts ?? [0])
        return LSP.Position(line: p.line, character: p.character)
    }

    private func offset(_ p: LSP.Position) -> Int {
        guard let m = model else { return 0 }
        return TextLines.offset(line: p.line, character: p.character, starts: m.lineStarts, length: m.text.utf16.count)
    }

    // MARK: Diagnostics

    /// `]d` `[d`: the caret to the next or previous problem of the file, round its end.
    func jumpDiagnostic(forward: Bool, in tv: CodeTextView) {
        guard let m = model, m.projection == nil else { return }
        let from = position(tv.caretOffset)
        guard let to = LSP.nextDiagnostic(from: from, in: m.diagnostics.map { .init(line: $0.line, character: $0.character) }, forward: forward) else { return }
        tv.place(caret: offset(to))
    }
}

/// The marks of the language server: a dot per line with a problem (red error, amber warning, blue note), ticks for them
/// on the minimap, and the caret line's problem as its trailing text.
struct IntelMarks: MarkSource {
    private let worst: [Int: LSPClient.Diagnostic]

    init(diagnostics: [LSPClient.Diagnostic]) {
        var w: [Int: LSPClient.Diagnostic] = [:]
        for d in diagnostics where w[d.line].map({ d.severity < $0.severity }) ?? true { w[d.line] = d }
        worst = w
    }

    private static func color(_ severity: Int) -> Color? {
        switch severity {
        case 1: Skin.red
        case 2: Skin.amber
        case 3: Skin.blue
        default: nil
        }
    }

    func gutter(line: Int) -> [GutterMark] {
        if let d = worst[line], let c = Self.color(d.severity) { return [GutterMark(line: line, shape: .badge(d.severity == 3 ? "•" : "●"), color: c)] }
        return []
    }

    func ticks() -> [MinimapTick] {
        worst.values.filter { $0.severity <= 2 }.sorted { $0.line < $1.line }.map { MinimapTick(line: $0.line, color: Self.color($0.severity)!) }
    }

    func caretText(line: Int) -> String? {
        guard let d = worst[line] else { return nil }
        let first = d.message.components(separatedBy: "\n").first ?? d.message
        return String(first.prefix(Tuning.Intel.messageLimit))
    }
}
