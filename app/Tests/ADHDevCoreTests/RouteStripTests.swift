import Foundation
import Testing
@testable import ADHDevCore

private func turn(_ id: Int, kind: String = "user", prompt: String, shown: String? = nil) -> Turn {
    var o: [String: Any] = ["id": id, "session": "s", "kind": kind, "started": "2026-12-02T10:0\(id):00.000Z", "prompt": prompt, "reply": "ok", "tools": [Any]()]
    o["shown"] = shown
    return try! Board.decoder.decode(Turn.self, from: JSONSerialization.data(withJSONObject: o))
}

struct RouteStripTests {
    @Test func oneDotPerUserTurnInOrder() {
        let items = RouteStrip.items([turn(1, prompt: "fix the login"), turn(2, prompt: "also the logout")])
        #expect(items.map(\.kind) == [.say, .say])
        #expect(items.map(\.turn) == [1, 2])
        #expect(items.map(\.text) == ["fix the login", "also the logout"])
        #expect(items[0].at == "2026-12-02T10:01:00.000Z")
        #expect(items[0].messageID == "p1")
    }

    @Test func gatePhrasesBecomeGates() {
        let items = RouteStrip.items(["Feels right", "Write them", "Approve", "Ship it", "Approve the plan, thanks"].enumerated().map { turn($0 + 1, prompt: $1) })
        #expect(items.allSatisfy { $0.kind == .gate })
    }

    @Test func gatesMatchCaseInsensitivelyAndTrimmed() {
        let items = RouteStrip.items([turn(1, prompt: "  ship it\n"), turn(2, prompt: "FEELS RIGHT")])
        #expect(items.map(\.kind) == [.gate, .gate])
        #expect(items[0].text == "ship it")
    }

    @Test func aPhraseInTheMiddleIsNotAGate() {
        #expect(RouteStrip.items([turn(1, prompt: "please ship it")]).map(\.kind) == [.say])
    }

    @Test func aBriefingCountsByWhatItShowed() {
        let items = RouteStrip.items([turn(1, kind: "seed", prompt: "instructions for Claude", shown: "fix the login"), turn(2, prompt: "go")])
        #expect(items.map(\.turn) == [1, 2])
        #expect(items[0].text == "fix the login")
    }

    @Test func aBriefingThatShowedNothingIsLeftOut() {
        let items = RouteStrip.items([turn(1, kind: "seed", prompt: "instructions for Claude"), turn(2, prompt: "go")])
        #expect(items.map(\.turn) == [2])
    }

    @Test func whatYouSawBeatsWhatClaudeGot() {
        #expect(RouteStrip.items([turn(1, prompt: "go\n\n---\nname the ticket", shown: "go")]).map(\.text) == ["go"])
    }
}
