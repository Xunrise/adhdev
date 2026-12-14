import Foundation
import Testing
@testable import ADHDevCore

private func pos(_ l: Int, _ c: Int) -> LSP.Position { .init(line: l, character: c) }
private func json(_ s: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(s.utf8)) }

struct LSPEditsTests {
    @Test func decodesLocationsAndLinks() {
        let locs = LSP.locations(json(#"[{"uri": "file:///a", "range": {"start": {"line": 3, "character": 4}, "end": {"line": 3, "character": 9}}}]"#))
        #expect(locs == [LSP.Location(uri: "file:///a", span: .init(start: pos(3, 4), end: pos(3, 9)))])
        let links = LSP.locations(json(#"""
        [{"targetUri": "file:///b", "targetRange": {"start": {"line": 0, "character": 0}, "end": {"line": 9, "character": 0}},
          "targetSelectionRange": {"start": {"line": 2, "character": 3}, "end": {"line": 2, "character": 6}}}]
        """#))
        #expect(links.first?.span.start == pos(2, 3))
        #expect(LSP.locations(json("null")).isEmpty)
    }
}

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
