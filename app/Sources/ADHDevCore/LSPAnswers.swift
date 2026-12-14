import Foundation

/// The language server's answers the editor's features show, decoded from the untyped JSON, and the choices made over
/// them.
extension LSP {
    // MARK: Diagnostics

    /// `]d` and `[d`: the first diagnostic after `from` (before it, going back), wrapping round the file; nil when there is
    /// none other than at `from` itself.
    public static func nextDiagnostic(from: Position, in positions: [Position], forward: Bool) -> Position? {
        let sorted = positions.sorted()
        if forward { return sorted.first { $0 > from } ?? sorted.first { $0 != from } }
        return sorted.last { $0 < from } ?? sorted.last { $0 != from }
    }
}
