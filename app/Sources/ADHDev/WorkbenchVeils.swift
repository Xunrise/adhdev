import ADHDevCore
import Foundation
import SwiftUI

/// Pseudocode over code: what the editor blurs, what the reader did about it, and the pieces they blurred themselves.
/// The pure rules are in `PseudoLayout`, `VeilState` and `Pieces` (ADHDevCore); this wires them to the open buffer and the daemon.
extension WorkbenchModel {
    /// The zoom, Claude's tree, the reader's sharp runs, pieces and hidden wishlang runs, or the text changed: lay the runs
    /// out again. Pieces find their lines again by their first line's text.
    func refreshLayout() {
        guard !openPath.isEmpty else { layout = PseudoLayout(); return }
        let lines = self.lines
        let firm = Veils.firm(pieces: Pieces.veils(pieces, lines: lines), wish: wishFile?.veils(wish.view) ?? [])
        layout = PseudoLayout.build(lines: lines, tree: pseudo, zoom: zoom, sharp: veilState.sharp, edited: editedSteps, status: stepStatus, firm: firm)
    }

    var veilState: VeilState { veilStates[openPath] ?? VeilState() }

    /// The gutter eye, za and "Blur" / "Unblur" in the right-click menu: the run over this line (0-based) turns sharp, or
    /// blurred again. The caret never does it.
    func toggleRun(at line: Int) {
        guard let r = layout.run(at: line) else { return }
        var st = veilState
        st.toggle(start: r.lines.lowerBound)
        veilStates[openPath] = st
    }

    /// What the keys and the mouse ask; the cursor's line is where za, zd and the pieces act.
    func perform(_ c: VeilCommand) {
        switch c {
        case .toggleAtCaret: toggleRun(at: caretLine - 1)
        case .blurAsOne(let r): blurAsOne(r)
        case .removePiece: removePiece(at: caretLine - 1)
        }
    }

    func hasPiece(at line: Int) -> Bool { pieces.contains { $0.placed(in: lines)?.contains(line) ?? false } }

    // MARK: Pieces

    private struct PieceList: Decodable { let pieces: [Piece] }
    private struct Deleted: Decodable { let deleted: Int }
    private struct PieceArgs: Encodable { let ticket: String; let path: String; let start: Int; let end: Int; let text: String }

    func loadPieces(of path: String) {
        let ticket = ticket
        Task {
            guard let list = try? await api.tool("piece.list", ["ticket": ticket, "path": path], as: PieceList.self), path == openPath else { return }
            // A piece made while the list was on its way is kept.
            pieces = list.pieces + pieces.filter { $0.id == nil }
        }
    }

    /// The selection becomes a piece: blurred at once under "summarising…", then under Claude's line from the daemon.
    /// Pieces it covers are replaced.
    private func blurAsOne(_ r: ClosedRange<Int>) {
        let lines = self.lines
        guard !openPath.isEmpty, r.upperBound < lines.count else { return }
        let replaced = Pieces.overlapping(pieces, lines: lines, range: r)
        let fresh = Pieces.new(r, lines: lines)
        pieces = pieces.filter { p in !replaced.contains(p) } + [fresh]
        // Sharp from the eye is not what a reader who has just made a piece wants to see.
        if let v = Pieces.veils([fresh], lines: lines).first {
            var st = veilState
            st.blur(start: v.from)
            veilStates[openPath] = st
        }
        let args = PieceArgs(ticket: ticket, path: openPath, start: r.lowerBound, end: r.upperBound, text: lines[r].joined(separator: "\n"))
        Task {
            for id in replaced.compactMap(\.id) { _ = try? await api.tool("piece.delete", ["id": id], as: Deleted.self) }
            let made = try? await api.tool("piece.add", args, as: Piece.self)
            guard args.path == openPath else { return }
            let sameAsFresh = { (p: Piece) in p.id == nil && p.start == fresh.start && p.end == fresh.end && p.first == fresh.first }
            if let i = pieces.firstIndex(where: sameAsFresh) {
                // The daemon was unreachable: the piece stays, saying Claude failed.
                var p = made ?? fresh
                if made == nil { p.summary = "" }
                pieces[i] = p
            } else if let id = made?.id {
                // Dropped (zd) while Claude was still reading it.
                _ = try? await api.tool("piece.delete", ["id": id], as: Deleted.self)
            }
        }
    }

    /// zd and "Remove piece": the pieces over this line (0-based).
    func removePiece(at line: Int) {
        let gone = pieces.filter { $0.placed(in: lines)?.contains(line) ?? false }
        guard !gone.isEmpty else { return }
        pieces = pieces.filter { p in !gone.contains(p) }
        Task { for id in gone.compactMap(\.id) { _ = try? await api.tool("piece.delete", ["id": id], as: Deleted.self) } }
    }
}

/// The gutter eye on each run's first line: slashed while the run is blurred.
final class VeilEyes: MarkSource {
    private weak var model: WorkbenchModel?
    init(model: WorkbenchModel) { self.model = model }

    func gutter(line: Int) -> [GutterMark] {
        guard let r = model?.layout.runs.first(where: { $0.lines.lowerBound == line }) else { return [] }
        return [GutterMark(line: line, shape: .eye(blurred: r.blurred), color: r.blurred ? Skin.purple.opacity(Tuning.Veil.eyeBlurred) : Skin.faint)]
    }
}
