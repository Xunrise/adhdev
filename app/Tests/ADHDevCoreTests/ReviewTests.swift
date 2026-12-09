import Foundation
import Testing
@testable import ADHDevCore

struct ReviewTests {
    func node(_ id: String, _ kind: String, _ min: Int, inherited: Bool = false) -> RouteGraph.Node {
        .init(id: id, kind: kind, turn: 1, text: nil, headline: nil, changes: nil, ev: nil, at: String(format: "2026-12-01T10:%02d:00.000Z", min), inherited: inherited)
    }
    func digest(shipped: Int = 0, found: Int = 0, unasked: Int = 0, evidence: [String] = [], xp: Int = 0, secs: Int = 1500) -> ReviewDigest {
        .init(block: 1, started: "2026-12-01T10:10:00.000Z", ended: "2026-12-01T10:35:00.000Z", durationS: secs, shipped: shipped, unasked: unasked, found: found, evidence: evidence, xp: xp)
    }

    @Test func theReplayIsTheSessionsOwnCardsInsideTheWindowInTimeOrder() {
        let r = RouteGraph(
            nodes: [node("old", "leg", 5), node("inh", "leg", 12, inherited: true), node("b", "leg", 20), node("a", "steer", 11), node("c1-0", "ev", 21),
                    node("br", "branch", 15), node("late", "leg", 40)],
            edges: [.init(from: "b", to: "c1-0", kind: "evidence")])
        #expect(Review.replay(r, digest()) == ["a", "b"], "outside, inherited, branch and hanging evidence stay out; time order, not array order")
        #expect(Review.replay(RouteGraph(nodes: [], edges: []), digest()).isEmpty)
        #expect(Review.replay(RouteGraph(nodes: [node("a", "leg", 11)], edges: []), .init(block: 1, started: "x", ended: "y", durationS: 0)).isEmpty)
    }

    @Test func theBannerSaysWhatLandedAndNothingScored() {
        #expect(Review.summary(digest(shipped: 2, found: 1, unasked: 3)) == "25 min · 2 shipped · 1 found by Claude · 3 not asked for")
        #expect(Review.summary(digest(shipped: 1)) == "25 min · 1 shipped")
        #expect(Review.summary(digest(secs: 20)) == "1 min · nothing landed")
        #expect(Review.evidence(digest(evidence: ["Restarts hold"])) == ["✓ Restarts hold"])
    }

    @Test func theDigestDecodesFromTheDaemonsJSON() throws {
        let json = #"{"block":3,"ref":null,"started":"2026-12-01T10:00:00.000Z","ended":"2026-12-01T10:25:00.000Z","duration_s":1500,"shipped":2,"unasked":0,"found":1,"evidence":["A"],"xp":25,"sessions":[]}"#
        let d = try Board.decoder.decode(ReviewDigest.self, from: Data(json.utf8))
        #expect(d == .init(block: 3, started: "2026-12-01T10:00:00.000Z", ended: "2026-12-01T10:25:00.000Z", durationS: 1500, shipped: 2, found: 1, evidence: ["A"], xp: 25))
    }
}
