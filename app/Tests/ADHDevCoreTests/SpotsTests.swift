import Foundation
import Testing
@testable import ADHDevCore

private func spot(_ file: String, _ line: Int = 1, fn: String? = nil, _ at: Double = 0) -> Spot {
    Spot(file: file, function: fn, line: line, at: Date(timeIntervalSince1970: at))
}

private func visited(_ files: String...) -> Spots {
    var s = Spots()
    for (i, f) in files.enumerated() { s.visit(spot(f, i + 1, Double(i))) }
    return s
}

struct SpotsOrderTests {
    @Test func newestFirstAndHereIsCurrent() {
        let s = visited("a.rs", "b.rs", "c.rs")
        #expect(s.recent.map(\.file) == ["c.rs", "b.rs", "a.rs"])
        #expect(s.current?.file == "c.rs")
    }

    @Test func revisitingAFileMovesItToTheFrontWithItsNewPlace() {
        var s = visited("a.rs", "b.rs", "c.rs")
        s.visit(spot("a.rs", 40, fn: "run", 9))
        #expect(s.recent.map(\.file) == ["a.rs", "c.rs", "b.rs"])
        #expect(s.current == spot("a.rs", 40, fn: "run", 9))
    }

    @Test func movingWithinTheCurrentFileKeepsOneSpot() {
        var s = visited("a.rs", "b.rs")
        s.visit(spot("b.rs", 77, fn: "later", 5))
        #expect(s.recent.count == 2 && s.recent[0].line == 77)
    }

    @Test func rememberingStopsAtTheLimit() {
        var s = Spots()
        for i in 0..<(Tuning.Spots.recent + 5) { s.visit(spot("f\(i).rs", 1, Double(i))) }
        #expect(s.recent.count == Tuning.Spots.recent)
        #expect(s.recent.first?.file == "f16.rs" && s.recent.last?.file == "f5.rs")
    }

    @Test func tabStepsPastHereAndWraps() {
        let s = visited("a.rs", "b.rs", "c.rs")
        #expect(s.step(from: 0) == 1 && s.step(from: 1) == 2 && s.step(from: 2) == 0)
        #expect(s.step(from: 0, back: true) == 2 && s.step(from: 1, back: true) == 0)
    }

    @Test func aSingleSpotHasNowhereToStep() {
        #expect(visited("a.rs").step(from: 0) == 0)
        #expect(Spots().step(from: 0) == 0)
    }
}

struct SpotsPinTests {
    @Test func pinsFillTheFirstFreeSlot() {
        var s = Spots()
        s.pin("a.rs"); s.pin("b.rs")
        #expect(s.slots == ["a.rs", "b.rs", nil, nil] && s.slot(of: "b.rs") == 1)
    }

    @Test func aFileIsPinnedOnce() {
        var s = Spots()
        s.pin("a.rs")
        let again = s.pin("a.rs")
        #expect(!again && s.pinned == ["a.rs"])
    }

    @Test func fifthPinHasNoSlot() {
        var s = Spots()
        for f in ["a", "b", "c", "d"] { s.pin(f) }
        let pinned = s.pin("e"), toggled = s.togglePin("e")
        #expect(!pinned && !toggled && s.pinned == ["a", "b", "c", "d"])
    }

    @Test func unpinningKeepsTheOtherNumbersAndTheGapIsReused() {
        var s = Spots()
        for f in ["a", "b", "c"] { s.pin(f) }
        s.unpin("b")
        #expect(s.slots == ["a", nil, "c", nil] && s.slot(of: "c") == 2)
        s.pin("d")
        #expect(s.slots == ["a", "d", "c", nil])
    }

    @Test func toggleFlipsBothWays() {
        var s = Spots()
        s.togglePin("a.rs")
        #expect(s.pinned == ["a.rs"])
        s.togglePin("a.rs")
        #expect(s.pinned.isEmpty)
    }

    @Test func aSlotJumpsToTheFilesLastSpotOrItsTop() {
        var s = visited("a.rs", "b.rs")
        s.pin("a.rs")
        s.pin("z.rs")
        #expect(s.target(slot: 0) == spot("a.rs", 1, 0))
        #expect(s.target(slot: 1)?.file == "z.rs" && s.target(slot: 1)?.line == 1)
        #expect(s.target(slot: 2) == nil && s.target(slot: 9) == nil && s.target(slot: -1) == nil)
    }

    @Test func dotsSkipHereAndThePinnedFilesAndStopAtFour() {
        var s = visited("a", "b", "c", "d", "e", "f", "g")
        s.pin("f")
        #expect(s.dots.map(\.file) == ["e", "d", "c", "b"])
        #expect(s.recent.count == 7 && s.cycle.count == 7)
    }

    @Test func pinsSurviveWhileTheirSpotsAgeOut() {
        var s = Spots()
        s.visit(spot("keep.rs"))
        s.pin("keep.rs")
        for i in 0..<Tuning.Spots.recent { s.visit(spot("f\(i).rs")) }
        #expect(s.pinned == ["keep.rs"] && s.recent.allSatisfy { $0.file != "keep.rs" })
        #expect(s.target(slot: 0)?.file == "keep.rs")
    }
}

struct SpotNamingTests {
    @Test func monograms() {
        #expect(Spots.monogram("backend/src/tools.rs") == "To")
        #expect(Spots.monogram("app/Sources/Stores.swift") == "St")
        #expect(Spots.monogram("a.rs") == "A")
        #expect(Spots.monogram(".gitignore") == "Gi")
    }

    private let code = """
    use std::fs;

    pub async fn load(x: u8) -> u8 {
        let y = compute(x);
        y
    }

    impl Foo {
        fn save(&self) {
            self.write();
        }
    }
    func swiftOne() {}
    public static void process(int n) {
        if (n > 0) {
    """

    @Test func functionAtALineIsTheNearestDeclarationAbove() {
        #expect(Spots.function(at: 4, in: code) == "load")
        #expect(Spots.function(at: 10, in: code) == "save")
        #expect(Spots.function(at: 13, in: code) == "swiftOne")
        #expect(Spots.function(at: 15, in: code) == "process")
    }

    @Test func noFunctionAboveGivesNil() {
        #expect(Spots.function(at: 1, in: code) == nil)
        #expect(Spots.function(at: 0, in: code) == nil)
        #expect(Spots.function(at: 3, in: "// fn mentioned in a comment\nlet x = 1") == nil)
    }

    @Test func aPropertyInitialisedByACallIsNotAMethod() {
        #expect(Spots.function(at: 2, in: "private let x = foo(1)\nlet y = 2") == nil)
    }

    @Test func rustSymbolsComeFromTheOutlineSoConstantsAndTypesCount() {
        let rust = "pub struct Recent {\n    pub run: fn(i32) -> i32,\n}\n\npub const TOOLS: &[u8] = &[\n    1,\n];\n\nfn load() {\n    x();\n}\n"
        #expect(Spots.symbol(at: 2, in: rust, path: "a.rs") == "Recent")
        #expect(Spots.symbol(at: 6, in: rust, path: "a.rs") == "TOOLS")
        #expect(Spots.symbol(at: 10, in: rust, path: "a.rs") == "load")
        #expect(Spots.symbol(at: 1, in: "// c\nfn f() {}", path: "a.rs") == nil)
        #expect(Spots.symbol(at: 4, in: code, path: "a.swift") == Spots.function(at: 4, in: code))
    }

    @Test func aStructFieldOfFunctionPointerTypeIsNotAMethod() {
        #expect(Spots.function(at: 2, in: "pub run: fn(i32) -> i32,\nlet y = 2") == nil)
    }

    @Test func aConstantWithATupleTypeOrAVisibilityScopeIsNotAMethod() {
        #expect(Spots.function(at: 2, in: "const PANE_KEY: (&str, &str) = (\"key\", \"k\");\nlet y = 2") == nil)
        #expect(Spots.function(at: 2, in: "pub(crate) const MAX: usize = 3;\nlet y = 2") == nil)
        #expect(Spots.function(at: 2, in: "public void run(int n) {\n  x()") == "run")
    }
}

struct SpotAgeTests {
    @Test func ageOfADate() {
        let now = Date(timeIntervalSince1970: 100_000)
        #expect(Formatting.age(now.addingTimeInterval(-20), now: now) == "now")
        #expect(Formatting.age(now.addingTimeInterval(-4 * 60), now: now) == "4m")
        #expect(Formatting.age(now.addingTimeInterval(-3 * 3600), now: now) == "3h")
        #expect(Formatting.age(now.addingTimeInterval(-2 * 86400), now: now) == "2d")
        #expect(Formatting.age(now.addingTimeInterval(60), now: now) == "now")
    }
}
