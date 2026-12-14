import Foundation
import Testing
@testable import ADHDevCore

struct ChangesTests {
    private static let commit = LineChanges.Commit(author: "Ada", time: 1_000_000, summary: "first lines")

    private func changes() -> LineChanges {
        LineChanges(lines: 5, added: [3], modified: [1], deleted: [2], blame: ["a", nil, "a", nil, nil], commits: ["a": Self.commit])
    }

    @Test func kindsComeFromTheSets() {
        let c = changes()
        #expect([0, 1, 3].map { c.kind(of: $0) } == [nil, .modified, .added])
        #expect(!c.isEmpty && LineChanges(lines: 3).isEmpty)
    }

    @Test func blameNamesTheAuthorOrSaysNotCommitted() {
        let c = changes()
        let now = Date(timeIntervalSince1970: 1_000_000 + 3 * 86400 + 5)
        #expect(c.blameText(line: 0, now: now) == "Ada, 3 days ago · first lines")
        #expect(c.blameText(line: 1, now: now) == "You · not committed yet")
        #expect(c.blameText(line: 4, now: now) == nil, "an unmarked line with no commit shows nothing")
        #expect(c.blameText(line: 9, now: now) == nil)
    }

    @Test func ageUsesTheLargestUnit() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        func age(_ s: Double) -> String { LineChanges.age(of: now.addingTimeInterval(-s), now: now) }
        #expect([age(5), age(60), age(7200), age(86400), age(14 * 86400), age(70 * 86400), age(800 * 86400)]
            == ["just now", "1 minute ago", "2 hours ago", "1 day ago", "2 weeks ago", "2 months ago", "2 years ago"])
        #expect(age(-100) == "just now")
    }

    @Test func decodesTheDaemonsAnswer() throws {
        let json = #"{"lines":3,"added":[2],"modified":[],"deleted":[1],"blame":["abc",null,null],"commits":{"abc":{"author":"Ada","time":5,"summary":"s"}}}"#
        let c = try JSONDecoder().decode(LineChanges.self, from: Data(json.utf8))
        #expect(c.added == [2] && c.deleted == [1] && c.blame == ["abc", nil, nil] && c.commits["abc"]?.author == "Ada")
    }
}

struct MinimapTests {
    private static let rust = """
    use std::fmt;

    /// Sorts by last opened.
    ///
    /// Second paragraph.
    #[derive(Debug)]
    pub struct Recent {
        a: u32,
    }

    impl Recent {
        fn new() -> Self { Recent { a: 1 } }
    }

    // not a doc comment
    fn plain() {}

    /** Block doc
     * continues here. */
    pub fn block() {}
    """

    @Test func itemsCarryTheirNamesRangesAndDocs() {
        let items = Syntax.items(Self.rust, path: "a.rs")
        #expect(items.map(\.name) == ["Recent", "impl Recent", "plain", "block"])
        #expect(items[0].start == 2 && items[0].end == 8, "the range starts at the doc comment")
        #expect(items[0].doc == "Sorts by last opened.")
        #expect(items[1].doc == "" && items[2].doc == "")
        #expect(items[3].doc == "Block doc continues here.")
    }

    @Test func otherLanguagesHaveNoItems() {
        #expect(Syntax.items("# title", path: "notes.md").isEmpty)
        #expect(Syntax.items("", path: "a.rs").isEmpty)
    }

    @Test func edgesFollowTheChanges() {
        let items = [CodeItem(name: "a", start: 0, end: 2), CodeItem(name: "b", start: 3, end: 5), CodeItem(name: "c", start: 6, end: 8)]
        let changes = LineChanges(lines: 9, added: [0, 1, 2, 4], modified: [], deleted: [8])
        #expect(Minimap.cards(items, changes: changes).map(\.edge) == [.added, .modified, .modified])
        #expect(Minimap.cards(items, changes: LineChanges(lines: 9)).map(\.edge) == [.unchanged, .unchanged, .unchanged])
        #expect(Minimap.cards(items, changes: nil).map(\.edge) == [.unchanged, .unchanged, .unchanged])
    }

    @Test func tilesCoverTheFileWithoutGaps() {
        let items = [CodeItem(name: "a", start: 2, end: 3, doc: "A."), CodeItem(name: "b", start: 6, end: 7)]
        let tiles = Minimap.tiles(items, lineCount: 10)
        #expect(tiles.map(\.name) == ["use …", "a", "b"])
        #expect(tiles.map(\.start) == [0, 2, 6] && tiles.map(\.end) == [1, 5, 9], "each runs to the next start, the last to the end")
        #expect(tiles[0].doc == "Imports" && tiles[1].doc == "A.")
        #expect(Minimap.tiles(Array(items.dropFirst()), lineCount: 8).map(\.name) == ["use …", "b"])
        #expect(Minimap.tiles([CodeItem(name: "a", start: 0, end: 1)], lineCount: 4).map(\.name) == ["a"], "no imports card when the first item starts the file")
        #expect(Minimap.tiles([], lineCount: 5).isEmpty)
    }

    @Test func consecutiveLinesBecomeOneRun() {
        let runs = Minimap.runs([1, 2, 3, 7, 9, 10])
        #expect(runs.map(\.start) == [1, 7, 9] && runs.map(\.count) == [3, 1, 2])
        #expect(Minimap.runs([]).isEmpty)
    }

    @Test func framesScaleToTheFileButAShortFileIsNotStretched() {
        let long = Minimap.frame(start: 50, length: 10, lineCount: 100, lineHeight: 10, height: 500)
        #expect(long.y == 250 && long.height == 50)
        let short = Minimap.frame(start: 5, length: 2, lineCount: 10, lineHeight: 10, height: 500)
        #expect(short.y == 50 && short.height == 20)
    }

    @Test func aClickCentresTheViewportAndStaysInTheFile() {
        // 100 lines * 10 = 1000 tall in a 500 tall minimap: scale 0.5; viewport 300
        #expect(Minimap.scrollOffset(clickY: 250, lineCount: 100, lineHeight: 10, height: 500, viewport: 300) == 350)
        #expect(Minimap.scrollOffset(clickY: 0, lineCount: 100, lineHeight: 10, height: 500, viewport: 300) == 0)
        #expect(Minimap.scrollOffset(clickY: 500, lineCount: 100, lineHeight: 10, height: 500, viewport: 300) == 700)
    }
}

struct EditorTuningTests {
    @Test func editor() {
        typealias T = Tuning.Editor
        #expect([T.changeBarWidth, T.minimapWidth, T.minimapNameHeight, T.minimapDocHeight, T.minimapTickWidth] == [3, 176, 11, 26, 4])
        #expect(T.linesDelay == 0.4)
    }
}
