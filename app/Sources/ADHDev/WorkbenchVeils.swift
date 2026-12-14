import ADHDevCore
import Foundation
import SwiftUI

/// Summaries over code: what the editor blurs, what the reader did about it, and the pieces they blurred themselves.
/// The pure rules are in `Veils`, `VeilState` and `Pieces` (ADHDevCore); this wires them to the open buffer and the daemon.
extension WorkbenchModel {
    /// Pieces first, then the runs a wishlang view hides, then Claude's blocks that touch neither. Nothing of Claude's until its summary is in (and none
    /// while the buffer has edits it has not seen); pieces find their lines again by their first line's text.
    func refreshVeils() {
        guard projection == nil, !openPath.isEmpty else { veils = []; return }
        let lines = self.lines
        let hidden = wishFile?.veils(wish.view) ?? []
        veils = Veils.compute(tree: pseudo, lines: lines, firm: Veils.firm(pieces: Pieces.veils(pieces, lines: lines), wish: hidden))
    }

    var veilState: VeilState { veilStates[openPath] ?? VeilState() }

    /// Blurred right now: the cursor inside a block keeps it sharp, as do the eye, za and zR.
    func isBlurred(_ v: Veil) -> Bool { veilState.isBlurred(v, caretLine: caretLine - 1) }

    /// The veil that blurs this line (the first blurred line to the last).
    func veil(covering line: Int) -> Veil? { veils.first { $0.from <= line && line <= $0.to } }

    /// What the editor draws: the veils that are blurred, with their cards.
    var blurredVeils: [Veil] { veils.filter(isBlurred) }

    /// The gutter eye and "Blur" / "Unblur" in the right-click menu: a blurred block turns sharp and stays so.
    func toggle(_ v: Veil) {
        var st = veilState
        st.toggle(v, caretLine: caretLine - 1)
        veilStates[openPath] = st
    }

    /// What the keys and the mouse ask; the cursor's line is where za, zd and the pieces act.
    func perform(_ c: VeilCommand) {
        let at = caretLine - 1
        var st = veilState
        switch c {
        case .toggleAtCaret:
            guard let v = veils.at(line: at) else { return }
            st.toggle(v, caretLine: at)
        case .showAll: st.showAll()
        case .hideAll: st.reset()
        case .blurAsOne(let r): blurAsOne(r); return
        case .removePiece: removePiece(at: at); return
        }
        veilStates[openPath] = st
    }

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
        // Sharp for zR and the eye is not what a reader who has just made a piece wants to see.
        if let v = Pieces.veils([fresh], lines: lines).first {
            var st = veilState
            st.blur(v)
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

/// The gutter eye on each block's first line: slashed while the block is blurred. Nothing after zR.
final class VeilEyes: MarkSource {
    private weak var model: WorkbenchModel?
    init(model: WorkbenchModel) { self.model = model }

    func gutter(line: Int) -> [GutterMark] {
        guard let model, !model.veilState.all, let v = model.veils.first(where: { $0.sig == line }) else { return [] }
        let blurred = model.isBlurred(v)
        return [GutterMark(line: line, shape: .eye(blurred: blurred), color: blurred ? Skin.purple.opacity(Tuning.Veil.eyeBlurred) : Skin.faint)]
    }
}
