import Foundation
import Testing
@testable import ADHDevCore

private func pos(_ l: Int, _ c: Int) -> LSP.Position { .init(line: l, character: c) }

struct LSPAnswersTests {
    @Test func theNextDiagnosticWrapsRoundTheFile() {
        let all = [pos(9, 0), pos(2, 4), pos(2, 1)]
        #expect(LSP.nextDiagnostic(from: pos(2, 1), in: all, forward: true) == pos(2, 4))
        #expect(LSP.nextDiagnostic(from: pos(5, 0), in: all, forward: true) == pos(9, 0))
        #expect(LSP.nextDiagnostic(from: pos(9, 0), in: all, forward: true) == pos(2, 1))
        #expect(LSP.nextDiagnostic(from: pos(2, 4), in: all, forward: false) == pos(2, 1))
        #expect(LSP.nextDiagnostic(from: pos(0, 0), in: all, forward: false) == pos(9, 0))
        #expect(LSP.nextDiagnostic(from: pos(2, 1), in: [pos(2, 1)], forward: true) == nil)
        #expect(LSP.nextDiagnostic(from: pos(0, 0), in: [], forward: false) == nil)
    }
}
