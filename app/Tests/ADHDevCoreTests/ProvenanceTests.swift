import Foundation
import Testing
@testable import ADHDevCore

struct ProvenanceTests {
    @Test func decodesTheDaemonsAnswerAndLooksUpOneBasedLines() throws {
        let json = #"{"lines":[{"who":"claude","sha":"abc"},{"who":"you","sha":null}],"source":"commits with a Claude co-author"}"#
        let p = try JSONDecoder().decode(Provenance.self, from: Data(json.utf8))
        #expect(p.who(line: 1) == .claude)
        #expect(p.who(line: 2) == .you)
        #expect(p.lines[1].sha == nil)
        #expect(p.who(line: 0) == nil)
        #expect(p.who(line: 3) == nil)
        #expect(p.source == "commits with a Claude co-author")
    }
}
