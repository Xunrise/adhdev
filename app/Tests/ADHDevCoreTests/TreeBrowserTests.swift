import Testing
@testable import ADHDevCore

private let paths = ["Cargo.toml", "README.md", "src/main.rs", "src/lib.rs", "src/util/mod.rs", "src/util/fmt.rs", "tests/api.rs"]
private let nodes = FileTree.build(paths)
private func sym(_ name: String, _ line: Int, depth: Int = 0, _ kind: Syntax.Symbol.Kind = .function) -> Syntax.Symbol {
    Syntax.Symbol(name: name, kind: kind, line: line, depth: depth)
}
private let outlines: [String: [Syntax.Symbol]] = [
    "src/main.rs": [sym("main", 3), sym("Cfg", 10, .type), sym("Cfg", 12, .impl), sym("new", 13, depth: 1)],
    "src/lib.rs": [sym("run", 1)],
]
private func outline(_ p: String) -> [Syntax.Symbol] { outlines[p] ?? [] }

private func browser(open: [String] = ["src", "src/util", "tests"]) -> TreeBrowser {
    var b = TreeBrowser()
    b.expanded = Set(open)
    return b
}
private func ids(_ l: TreeLayout) -> [String] { l.rows.map(\.id) }

struct FileKindTests {
    @Test func iconsFollowTheExtension() {
        #expect(FileKind.of("src/main.rs") == .rust)
        #expect(FileKind.of("A.java") == .java)
        #expect(FileKind.of("Cargo.toml") == .config)
        #expect(FileKind.of("README.md") == .markdown)
        #expect(FileKind.of("install.sh") == .shell)
        #expect(FileKind.of("LICENSE") == .text)
        #expect(FileKind.of("a.RS") == .rust)
    }
}

struct TreeLayoutTests {
    @Test func foldedFoldersHideTheirChildren() {
        let l = TreeBrowser().layout(nodes, relevant: [], outline: outline)
        #expect(ids(l) == ["src", "tests", "Cargo.toml", "README.md"])
        #expect(l.rows[0].kind == .folder(open: false))
        #expect(l.hiddenTotal == 0)
    }

    @Test func symbolsShowUnderTheirFileOneLevelDeeperAndMembersTwo() {
        var b = browser()
        b.toggleSymbolsAll()
        let l = b.layout(nodes, relevant: [], outline: outline)
        let main = l.rows.firstIndex { $0.id == "src/main.rs" }!
        #expect(l.rows[main].depth == 1)
        #expect(l.rows[(main + 1)...(main + 4)].map(\.id) == ["src/main.rs#3", "src/main.rs#10", "src/main.rs#12", "src/main.rs#13"])
        #expect(l.rows[(main + 1)...(main + 4)].map(\.depth) == [2, 2, 2, 3])
        #expect(l.rows[main + 1].line == 3)
        // A file without symbols adds no rows.
        #expect(!ids(l).contains { $0.hasPrefix("README.md#") })
    }

    @Test func sTogglesOneFileAndCapitalSEveryFileForgettingTheExceptions() {
        var b = browser()
        var l = b.layout(nodes, relevant: [], outline: outline)
        b.cursor = "src/main.rs"
        b.toggleSymbols(in: l)
        l = b.layout(nodes, relevant: [], outline: outline)
        #expect(b.showsSymbols("src/main.rs") && !b.showsSymbols("src/lib.rs"))
        b.toggleSymbolsAll()                       // everything on, the exception is forgotten
        #expect(b.showsSymbols("src/main.rs") && b.showsSymbols("src/lib.rs"))
        l = b.layout(nodes, relevant: [], outline: outline)
        b.cursor = "src/lib.rs"
        b.toggleSymbols(in: l)                     // one file off while all are on
        #expect(!b.showsSymbols("src/lib.rs") && b.showsSymbols("src/main.rs"))
        b.toggleSymbolsAll()                       // all off
        #expect(!b.showsSymbols("src/main.rs") && !b.showsSymbols("src/lib.rs"))
    }

    @Test func aFilterListsMatchingFilesByPathWhateverIsFolded() {
        let b = browser(open: [])
        let l = b.layout(nodes, relevant: [], outline: outline, filter: "UTIL")
        #expect(ids(l) == ["src/util/fmt.rs", "src/util/mod.rs"])
        #expect(l.rows.map(\.name) == ["src/util/fmt.rs", "src/util/mod.rs"])
        #expect(l.rows.allSatisfy { $0.depth == 0 })
        #expect(b.layout(nodes, relevant: [], outline: outline, filter: "zzz").rows.isEmpty)
    }

    @Test func aFilterKeepsTrimmingAndSymbols() {
        var b = browser(open: [])
        b.toggleTrimAll()
        b.showSymbols(of: ["src/main.rs"])
        let l = b.layout(nodes, relevant: ["src/main.rs"], outline: outline, filter: "src")
        #expect(ids(l) == ["src/main.rs", "src/main.rs#3", "src/main.rs#10", "src/main.rs#12", "src/main.rs#13"])
        #expect(l.hiddenTotal == 6)
    }

    @Test func showSymbolsOnlyAddsAndToggleSymbolsOfFlipsOneFile() {
        var b = browser()
        b.showSymbols(of: ["src/main.rs", "src/lib.rs"])
        b.showSymbols(of: ["src/main.rs"])
        #expect(b.showsSymbols("src/main.rs") && b.showsSymbols("src/lib.rs"))
        b.toggleSymbols(of: "src/lib.rs")
        #expect(b.showsSymbols("src/main.rs") && !b.showsSymbols("src/lib.rs"))
    }

    @Test func trimmingKeepsRelevantFilesAndTheFoldersAboveThem() {
        var b = browser()
        b.toggleTrimAll()
        let l = b.layout(nodes, relevant: ["src/util/fmt.rs", "README.md"], outline: outline)
        #expect(ids(l) == ["src", "src/util", "src/util/fmt.rs", "README.md"])
        #expect(l.hiddenTotal == 5)
        // `tests` has nothing relevant: gone. `src` hides main, lib and util/mod.
        #expect(l.rows[0].hidden == 3)
        #expect(l.rows[1].hidden == 1)
    }

    @Test func pTrimsOneFolderAndLeavesTheRestWhole() {
        var b = browser()
        var l = b.layout(nodes, relevant: ["src/lib.rs"], outline: outline)
        b.cursor = "src/main.rs"
        b.toggleTrim(in: l)
        #expect(b.cursor == "src")                 // the cursor goes to the folder
        l = b.layout(nodes, relevant: ["src/lib.rs"], outline: outline)
        #expect(ids(l) == ["src", "src/lib.rs", "tests", "tests/api.rs", "Cargo.toml", "README.md"])
        #expect(l.rows[0].hidden == 3)
        #expect(l.hiddenTotal == 3)
        b.toggleTrim(in: l)                        // again: whole
        l = b.layout(nodes, relevant: ["src/lib.rs"], outline: outline)
        #expect(l.hiddenTotal == 0)
        #expect(ids(l).contains("src/main.rs"))
    }

    @Test func pInsideATrimmedTreeShowsThatFolderWhole() {
        var b = browser()
        b.toggleTrimAll()
        var l = b.layout(nodes, relevant: ["src/lib.rs"], outline: outline)
        #expect(ids(l) == ["src", "src/lib.rs"])
        b.cursor = "src/lib.rs"
        b.toggleTrim(in: l)                        // src whole again
        l = b.layout(nodes, relevant: ["src/lib.rs"], outline: outline)
        #expect(ids(l).filter { $0.hasPrefix("src/") } == ["src/util", "src/util/fmt.rs", "src/util/mod.rs", "src/lib.rs", "src/main.rs"])
        #expect(!ids(l).contains("tests"))         // the rest is still trimmed
    }

    @Test func capitalPForgetsTheFolderChoices() {
        var b = browser()
        let l = b.layout(nodes, relevant: [], outline: outline)
        b.cursor = "tests"
        b.toggleTrim(in: l)
        b.toggleTrimAll()
        #expect(b.trimToggled.isEmpty && b.trimAll)
        b.toggleTrimAll()
        #expect(b.layout(nodes, relevant: [], outline: outline).hiddenTotal == 0)
    }

    @Test func aFolderWithNoFilesIsNotHiddenByTrimming() {
        var b = TreeBrowser()
        b.toggleTrimAll()
        let empty = [FileTree.Node(name: "docs", path: "docs", isDirectory: true, children: [])]
        #expect(ids(b.layout(empty, relevant: [], outline: outline)) == ["docs"])
    }

    @Test func settleMovesTheCursorOfAGoneRowToItsNearestFolderThatShows() {
        var b = browser()
        let before = b.layout(nodes, relevant: ["src/util/fmt.rs"], outline: outline)
        b.cursor = "tests/api.rs"
        b.toggleTrimAll()
        let after = b.layout(nodes, relevant: ["src/util/fmt.rs"], outline: outline)
        #expect(before.index(of: b.cursor) != nil && after.index(of: b.cursor) == nil)
        b.settle(in: after)
        #expect(b.cursor == "src")                 // `tests` is hidden too, so the first row
        b.cursor = "src/main.rs#3"
        b.settle(in: after)
        #expect(b.cursor == "src")
    }
}

struct TreePreviewTests {
    private func setup() -> (TreeBrowser, TreeLayout) {
        var b = browser()
        b.toggleSymbolsAll()
        return (b, b.layout(nodes, relevant: [], outline: outline))
    }

    @Test func movingOverAFilePreviewsItWithoutKeepingIt() {
        var (b, l) = setup()
        b.cursor = "src"
        let spot = b.move(by: 1, in: l)           // src/util
        #expect(spot == nil)                       // a folder leaves the preview alone
        #expect(b.shown == nil)
        b.cursor = "src/lib.rs"
        #expect(b.move(by: 1, in: l) == .init("src/lib.rs", line: 1))   // its symbol `run`
        #expect(b.shown == .init("src/lib.rs", line: 1))
        #expect(b.kept == nil)
    }

    @Test func enterKeepsTheFileAndClearsThePreview() {
        var (b, l) = setup()
        b.cursor = "src/lib.rs"
        b.move(by: 0, in: l)
        #expect(b.preview == .init("src/lib.rs"))
        let row = l.rows[l.index(of: "src/lib.rs")!]
        #expect(b.enter(row) == .init("src/lib.rs"))
        #expect(b.kept == "src/lib.rs" && b.preview == nil)
        #expect(b.shown == .init("src/lib.rs"))
    }

    @Test func enterOnASymbolKeepsItsFileAtTheSymbolsLine() {
        var (b, l) = setup()
        let row = l.rows[l.index(of: "src/main.rs#10")!]
        #expect(b.enter(row) == .init("src/main.rs", line: 10))
        #expect(b.kept == "src/main.rs")
    }

    @Test func previewingTheKeptFileAtItsTopShowsNothingExtra() {
        var (b, l) = setup()
        b.didOpen("src/main.rs")
        b.cursor = "src/lib.rs"
        b.move(by: 0, in: l)
        #expect(b.preview != nil)
        b.cursor = "src/main.rs"
        b.move(by: 0, in: l)
        #expect(b.preview == nil && b.shown == .init("src/main.rs"))
        // Its symbols still jump within it.
        b.cursor = "src/main.rs"
        #expect(b.move(by: 1, in: l) == .init("src/main.rs", line: 3))
    }

    @Test func dropGoesBackToTheKeptFile() {
        var (b, l) = setup()
        b.didOpen("src/main.rs")
        b.cursor = "tests/api.rs"
        b.move(by: 0, in: l)
        #expect(b.shown?.path == "tests/api.rs")
        b.drop()
        #expect(b.shown == .init("src/main.rs"))
    }

    @Test func editingAPreviewKeepsIt() {
        var (b, l) = setup()
        b.didOpen("src/main.rs")
        b.cursor = "tests/api.rs"
        b.move(by: 0, in: l)
        b.adoptPreview()
        #expect(b.kept == "tests/api.rs" && b.preview == nil)
        b.adoptPreview()                           // nothing to adopt: no change
        #expect(b.kept == "tests/api.rs")
    }

    @Test func enterOnAFolderFoldsItAndKeepsThePreview() {
        var (b, l) = setup()
        b.cursor = "src/lib.rs"
        b.move(by: 0, in: l)
        let folder = l.rows[l.index(of: "tests")!]
        #expect(b.enter(folder) == nil)
        #expect(!b.expanded.contains("tests"))
        #expect(b.preview == .init("src/lib.rs"))
        b.enter(folder)
        #expect(b.expanded.contains("tests"))
    }

    @Test func movingClampsAtBothEnds() {
        var (b, l) = setup()
        b.cursor = nil
        b.move(by: -1, in: l)                      // no cursor: k lands on the last row
        #expect(b.cursor == l.rows.last!.id)
        b.move(by: 5, in: l)
        #expect(b.cursor == l.rows.last!.id)
        b.cursor = l.rows[0].id
        b.move(by: -3, in: l)
        #expect(b.cursor == l.rows[0].id)
    }

    @Test func didOpenKeepsTheFileAndUnfoldsItsFolders() {
        var b = TreeBrowser()
        b.didOpen("src/util/fmt.rs")
        #expect(b.kept == "src/util/fmt.rs")
        #expect(b.expanded == ["src", "src/util"])
    }

    @Test func zcOnASymbolHidesTheFilesSymbolsAndGoesUpToTheFile() {
        var (b, l) = setup()
        b.cursor = "src/main.rs#10"
        b.fold(.close, in: l)
        #expect(!b.showsSymbols("src/main.rs") && b.cursor == "src/main.rs")
        l = b.layout(nodes, relevant: [], outline: outline)
        b.fold(.open, in: l)
        #expect(b.showsSymbols("src/main.rs"))
        b.fold(.open, in: l)                       // zo twice stays open
        #expect(b.showsSymbols("src/main.rs"))
        b.cursor = "src"
        b.fold(.close, in: l)
        #expect(!b.expanded.contains("src"))
        b.fold(.toggle, in: l)
        #expect(b.expanded.contains("src"))
    }
}

struct VisitPathTests {
    private let mainSyms = outlines["src/main.rs"]!

    @Test func theSameFileAndSymbolInARowIsOneStep() {
        var p = VisitPath()
        p.record(path: "src/main.rs", line: 4, symbols: mainSyms)
        p.record(path: "src/main.rs", line: 8, symbols: mainSyms)      // still in `main`
        p.record(path: "src/main.rs", line: 14, symbols: mainSyms)     // `new`
        p.record(path: "src/lib.rs", line: 0, symbols: outlines["src/lib.rs"]!)   // above `run`: no symbol
        p.record(path: "src/main.rs", line: 4, symbols: mainSyms)      // back again counts
        #expect(p.visits.map(\.symbolLine) == [3, 13, nil, 3])
        #expect(p.visits.map(\.path) == ["src/main.rs", "src/main.rs", "src/lib.rs", "src/main.rs"])
        #expect(p.files == ["src/main.rs", "src/lib.rs"])
    }

    @Test func onlyTheLatestStepsAreKept() {
        var p = VisitPath()
        for i in 0..<(Tuning.Tree.pathSteps + 5) { p.record(path: "f\(i).rs", line: 0, symbols: []) }
        #expect(p.visits.count == Tuning.Tree.pathSteps)
        #expect(p.visits.first?.path == "f5.rs")
    }

    @Test func marksLandOnTheSymbolRowWhenSymbolsShowElseOnTheFileElseOnTheFolder() {
        var p = VisitPath()
        p.record(path: "src/main.rs", line: 14, symbols: mainSyms)
        p.record(path: "src/lib.rs", line: 2, symbols: outlines["src/lib.rs"]!)
        p.record(path: "src/util/fmt.rs", line: 0, symbols: [])

        var b = browser(open: ["src"])
        b.toggleSymbolsAll()
        var l = b.layout(nodes, relevant: [], outline: outline)
        var m = p.marks(in: l)
        #expect(m.map(\.step) == [0, 1, 2])
        #expect(l.rows[m[0].row].id == "src/main.rs#13")
        #expect(l.rows[m[1].row].id == "src/lib.rs#1")
        #expect(l.rows[m[2].row].id == "src/util")      // util is folded: the nearest folder above it

        b.toggleSymbolsAll()
        l = b.layout(nodes, relevant: [], outline: outline)
        m = p.marks(in: l)
        #expect(l.rows[m[0].row].id == "src/main.rs")
        #expect(l.rows[m[1].row].id == "src/lib.rs")
    }

    @Test func aStepInATrimmedAwayFileHasNoMarkUnlessAFolderAboveShows() {
        var p = VisitPath()
        p.record(path: "tests/api.rs", line: 0, symbols: [])
        var b = browser()
        b.toggleTrimAll()
        let l = b.layout(nodes, relevant: [], outline: outline)
        #expect(p.marks(in: l).isEmpty)
    }
}

struct SyntaxOutlineTests {
    @Test func rustItemsAndTheMembersOfAnImpl() {
        let rs = """
        //! module doc
        use std::fmt;

        /// A config.
        #[derive(Debug)]
        pub struct Cfg { a: u8 }

        impl Cfg {
            pub fn new() -> Self { Cfg { a: 1 } }
            fn helper(&self) {}
        }

        impl fmt::Display for Cfg {
            fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result { Ok(()) }
        }

        enum Mode { A, B }
        trait Run { fn go(&self); }
        const MAX: usize = 3;
        mod inner { pub fn deep() {} }

        #[test]
        fn it_works() {}
        """
        let out = Syntax.outline(rs, path: "src/lib.rs")
        #expect(out.map(\.name) == ["Cfg", "Cfg", "new", "helper", "fmt::Display for Cfg", "fmt", "Mode", "Run", "go", "MAX", "inner", "deep", "it_works"])
        #expect(out.map(\.depth) == [0, 0, 1, 1, 0, 1, 0, 0, 1, 0, 0, 1, 0])
        #expect(out.map(\.kind) == [.type, .impl, .function, .function, .impl, .function, .enumeration, .trait, .function, .constant, .module, .function, .function])
        // The line is the item's own, below its doc comment and attributes.
        #expect(out[0].line == 5)
        #expect(out.last?.line == 22)
    }

    @Test func javaClassesAndTheirMethods() {
        let java = """
        package a;

        @Service
        public class Pay {
            private int x;
            public Pay() {}
            @Override
            public void run() {}
            enum Mode { A, B }
        }

        interface Gate { void open(); }
        """
        let out = Syntax.outline(java, path: "Pay.java")
        #expect(out.map(\.name) == ["Pay", "Pay", "run", "Mode", "Gate", "open"])
        #expect(out.map(\.depth) == [0, 1, 1, 1, 0, 1])
        #expect(out[0].line == 2)
    }

    @Test func otherLanguagesAndBrokenTextGiveNoSymbols() {
        #expect(Syntax.outline("# title", path: "README.md").isEmpty)
        #expect(Syntax.outline("", path: "a.rs").isEmpty)
    }

    @Test func theEnclosingSymbolIsTheLastOneAtOrAboveTheLine() {
        let s = [sym("a", 2), sym("b", 8)]
        #expect(Syntax.enclosing(line: 1, in: s) == nil)
        #expect(Syntax.enclosing(line: 2, in: s)?.name == "a")
        #expect(Syntax.enclosing(line: 30, in: s)?.name == "b")
    }
}

struct VisitPathsTests {
    @Test func eachModeKeepsItsOwnPath() {
        var p = VisitPaths()
        p.record(mode: .code, path: "src/main.rs", line: 0, symbols: [])
        p.record(mode: .code, path: "src/lib.rs", line: 0, symbols: [])
        p.record(mode: .review, path: "src/util/fmt.rs", line: 0, symbols: [])
        #expect(p[.review].visits.map(\.path) == ["src/util/fmt.rs"])
        #expect(p[.code].visits.map(\.path) == ["src/main.rs", "src/lib.rs"])
        #expect(p[.plan].visits.isEmpty)
    }
}
