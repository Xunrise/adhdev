import Foundation
import Testing
@testable import ADHDevCore

struct LadderUnitTests {
    private static let json = """
    {"units":[
     {"id":1,"idx":1,"title":"Read","test_name":"reads","test_code":"","check_cmd":"","card":"c","files":["src/lib.rs"],"status":"green","tries":2,"help_level":1,
      "red_msg":"panicked","green_msg":"reads passes","secs":41.2,"diff":null,"change":"- a","steps":[{"kind":"edit","what":"w","why":"y"}],"started":"t","greened":"t"},
     {"id":2,"idx":2,"title":"Filed","test_name":"","test_code":"","check_cmd":"reads a line","card":"","files":[],"status":"todo","tries":0,"help_level":0,
      "red_msg":null,"green_msg":null,"secs":null,"diff":null,"change":null,"steps":[],"started":null,"greened":null}]}
    """

    private func units() throws -> [LadderUnit] { try Board.decoder.decode(LadderList.self, from: Data(Self.json.utf8)).units }

    @Test func decodesTheDaemonsUnitList() throws {
        let u = try units()
        #expect(u[0].status == .passing && u[0].runnable && u[0].steps.first?.kind == "edit" && u[0].redMsg == "panicked")
        #expect(!u[1].runnable && u[1].checkCmd == "reads a line" && u[1].testFile == "src/lib.rs")
    }

    @Test func currentIsTheRunningThenThePickedThenTheFirstRunnableNotGreen() throws {
        let u = try units()
        #expect(Ladder.current(u, picked: nil, running: nil)?.id == 2, "no runnable left: the filed one")
        #expect(Ladder.current(u, picked: 1, running: nil)?.id == 1)
        #expect(Ladder.current(u, picked: 1, running: 2)?.id == 2)
    }

    @Test func summaryNamesTriesAndSeconds() throws {
        #expect(Ladder.summary(try units()[0], runningTry: nil) == "red → green in 2 tries · 41s")
    }

    @Test func autoStatusDecodesTryAndFormatsItsLine() throws {
        let s = try Board.decoder.decode(AutoStatus.self, from: Data(#"{"ticket":"T","session":"auto:T","running":true,"autoplay":true,"unit":1,"idx":1,"try":2,"phase":"unit 1 · try 2"}"#.utf8))
        #expect(s.attempt == 2 && s.line == "⟳ unit 1 · try 2")
    }

    @Test func tutorPromptCarriesTheBriefTheFileItsDiagnosticsAndTheRunTail() throws {
        let p = Ladder.tutorPrompt(question: "why?", unit: try units()[0], file: "src/lib.rs", diagnostics: ["src/lib.rs:3 oops"], runTail: "FAILED")
        for part in ["Never write the solution", "Open file: src/lib.rs", "src/lib.rs:3 oops", "FAILED", "Question: why?", "Test: reads"] { #expect(p.contains(part), Comment(rawValue: part)) }
        #expect(Ladder.tail("a\nb\nc", lines: 2) == "b\nc")
    }
}
