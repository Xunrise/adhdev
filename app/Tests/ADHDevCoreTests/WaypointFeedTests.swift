import Foundation
import Testing
@testable import ADHDevCore

private func note(_ id: Int, _ title: String, _ marks: [String?] = [], by: String = "you", away: Bool = false) -> Note {
    let lines = marks.enumerated().map { i, m -> [String: Any] in ["text": "l\(i)", "mark": m as Any? ?? NSNull()] }
    let o: [String: Any] = ["id": id, "key": "K", "title": title, "lines": lines, "was": [Any](), "pinned": false, "suggested": false,
                            "away": away, "by": by, "created": "t"]
    return try! JSONDecoder().decode(Note.self, from: JSONSerialization.data(withJSONObject: o))
}

private func walk(_ files: [String]) -> VisitPath {
    var p = VisitPath()
    for f in files { p.record(path: f, line: 0, symbols: []) }
    return p
}

private func feed(_ notes: [Note] = [], _ path: VisitPath = VisitPath(), _ existing: WaypointCase = .init()) -> [WaypointAction] {
    guard case .batch(let a) = WaypointFeed.actions(notes: notes, path: path, symbol: { _, _ in nil }, existing: existing, by: "martin", at: "t")
    else { return [] }
    return a
}

private func ids(_ a: [WaypointAction]) -> [String] {
    a.compactMap {
        switch $0 {
        case .addBounty(let b): "+\(b.id)"
        case .updateBounty(let id, _): "~\(id)"
        case .addTrailNode(let n): "+\(n.id)<\(n.parent ?? "")"
        case .setTrailHead(_, let id): "@\(id)"
        case .batch: nil
        }
    }
}

struct WaypointFeedTests {
    @Test func aNoteIsSolvedWhenEveryLineIsProvenChasingWhenSomeAreAndOpenOtherwise() {
        #expect(WaypointFeed.state(note(1, "a", ["ok", "ok"])) == "solved")
        #expect(WaypointFeed.state(note(1, "a", ["ok", "open"])) == "chasing")
        #expect(WaypointFeed.state(note(1, "a", [nil])) == "open")
        #expect(WaypointFeed.state(note(1, "a")) == "open")
    }

    @Test func newNotesAreAddedKnownOnesUpdatedAndAwayOnesLeftOut() {
        let notes = [note(1, "a"), note(2, "b", by: "claude"), note(3, "c", away: true)]
        #expect(ids(feed(notes)) == ["+adhd-note-1", "+adhd-note-2"])
        #expect(ids(feed(notes, VisitPath(), .init(bounties: [.init(id: "adhd-note-1")]))) == ["~adhd-note-1", "+adhd-note-2"])
        guard case .addBounty(let b) = feed([note(2, "b", by: "claude")])[0] else { Issue.record("no bounty"); return }
        #expect(b.origin == "claude" && b.n == 1)
    }

    @Test func thePathBecomesATrailFromAStartNodeEndingAtTheHead() {
        let a = feed([], walk(["src/a.rs", "src/b.rs"]))
        #expect(ids(a) == ["+adhd-start<", "+adhd-v-0<adhd-start", "+adhd-v-1<adhd-v-0", "@adhd-v-1"])
        guard case .addTrailNode(let n) = a[2] else { Issue.record("no node"); return }
        #expect(n.label == "b.rs:1" && n.view == .init(type: "code", ref: "src/b.rs:1"))
    }

    @Test func aRerunAddsOnlyNewStepsAndReusesThePersonsOwnStart() {
        let existing = WaypointCase(trail: [.init(id: "t-1", by: "martin"), .init(id: "adhd-v-0", by: "martin", parent: "t-1")])
        #expect(ids(feed([], walk(["a.rs", "b.rs"]), existing)) == ["+adhd-v-1<adhd-v-0", "@adhd-v-1"])
    }

    @Test func stepsThatFellOffThePathAreNeitherAddedAgainNorReshuffled() {
        let n = Tuning.Tree.pathSteps
        let before = walk((0..<n).map { "f\($0).rs" })
        let synced = WaypointCase(trail: [.init(id: "adhd-start", by: "martin")] + (0..<n).map { .init(id: "adhd-v-\($0)", by: "martin") })
        let after = walk((0..<(n + 2)).map { "f\($0).rs" })
        #expect(before.dropped == 0 && after.dropped == 2)
        #expect(ids(feed([], after, synced)) == ["+adhd-v-\(n)<adhd-v-\(n - 1)", "+adhd-v-\(n + 1)<adhd-v-\(n)", "@adhd-v-\(n + 1)"])
    }

    @Test func encodesAsWaypointActions() throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WaypointAction.batch([.setTrailHead(by: "martin", id: "x")]))) as! [String: Any]
        #expect(json["type"] as? String == "batch")
        let first = (json["actions"] as! [[String: Any]])[0]
        #expect(first["type"] as? String == "setTrailHead" && first["id"] as? String == "x" && first["by"] as? String == "martin")
    }
}
