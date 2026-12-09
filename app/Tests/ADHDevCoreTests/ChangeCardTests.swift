import Foundation
import Testing
@testable import ADHDevCore

@Suite struct ChangeCardTests {
    func route() throws -> RouteGraph { try Board.decoder.decode(RouteGraph.self, from: fixture("route-sample")) }

    @Test func decodesRoute() throws {
        let r = try route()
        #expect(r.nodes.count == 5 && r.edges.count == 2)
        #expect(r.nodes[4].changes == nil && r.nodes[3].turn == nil)
    }

    @Test func buildsOneCardPerLegWithChanges() throws {
        let cards = ChangeCard.cards(from: try route())
        #expect(cards.keys.sorted() == [1], "leg without changes has no card")
        let c = try #require(cards[1])
        #expect(c.headline == "Restarts work")
        #expect(c.rows.count == 4, "capped at 4")
        #expect(c.rows.map(\.tone) == [.ok, .warn, .warn, .ok])
        #expect(c.rows.map(\.tag) == [.none, .notAsked, .foundByClaude, .none])
        #expect(c.evidence == ["tests 41 green"])
    }

    @Test func stripsOnlyTheChangesBlock() {
        let code = "```swift\nlet a = 1\n```"
        let reply = "Done.\n\n```changes\nheadline: X\n- a | Shipped\n```\n\n\(code)"
        #expect(ChangesBlock.strip(reply) == "Done.\n\n\n\(code)")
        #expect(ChangesBlock.strip("Just text") == "Just text")
        let open = "Done.\n```changes\nheadline: X"
        #expect(ChangesBlock.strip(open) == open)
        #expect(ChangesBlock.strip(code) == code)
    }

    @Test func cleanHidesTheBlockVerboseKeepsIt() {
        let text = "Done.\n```changes\nheadline: X\n```"
        let m = ThreadMessage(id: "t1", role: .claude, blocks: [.text(text)], turn: 1, round: nil, at: nil, live: false)
        #expect(ThreadClean.messages([m]).first?.blocks == [.text("Done.")])
    }
}
