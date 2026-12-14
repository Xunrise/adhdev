import Foundation
import Testing
@testable import ADHDevCore

/// Fixtures captured from the wishlang demo project (`wishlang lsp`, `wish/fileState` on src/browser.rs, and the journal's tip).
private func fixture(_ name: String, _ ext: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func state(_ name: String) throws -> WishState {
    WishState(json: try JSONSerialization.jsonObject(with: fixture(name, "json")))
}

private func browserLines() throws -> [String] {
    String(decoding: try fixture("wish-browser", "rs"), as: UTF8.self).components(separatedBy: "\n")
}

private func tip(lines: [Int] = [12, 13, 14, 15]) throws -> WishCycle {
    let message = String(decoding: try fixture("wish-journal-tip", "txt"), as: UTF8.self).trimmingCharacters(in: .newlines)
    return try #require(WishCycle(.init(cycle: true, sha: "a4e1054", message: message, files: ["src/browser.rs", ".wish/log"], lines: lines)))
}

private func file(_ state: WishState, cycle: WishCycle? = nil) throws -> WishFile {
    WishFile(state: state, cycle: cycle, path: "src/browser.rs", lines: try browserLines())
}

struct WishStateTests {
    @Test func readsTheLinesNamesAndBlocksOfAFileState() throws {
        let s = try state("wish-filestate-browser")
        #expect(s.generated.count == 40 && s.prototype.count == 13 && s.blocks.count == 11 && s.pending.isEmpty)
        #expect(s.prototype.contains(11) && s.generated.contains(12) && !s.generated.contains(16))
        #expect(s.blocks[1].item == "WindowSize" && (s.blocks[1].start, s.blocks[1].end) == (4, 6))
        #expect(s.block(at: 40)?.item == "MinimalBrowser::show" && s.block(at: 16) == nil)
        let p = try state("wish-filestate-pending")
        #expect(p.pending == [66: ["MinimalBrowser::reload_all"]])
    }

    @Test func anEmptyOrBrokenReplyIsEmpty() {
        #expect(WishState(json: nil).isEmpty && WishState(json: "no").isEmpty && WishState(json: [String: Any]()).isEmpty)
    }
}

struct WishHoverTests {
    @Test func takesTheMarkdownApart() throws {
        let s = try state("wish-filestate-browser")
        let first = WishHover(s.blocks[0].hover)
        #expect(first.head == "⚙ generated · cycle ok · 3 weeks ago · prototype")
        #expect(first.reason.hasPrefix("I added src/browser.rs with MinimalBrowser and WindowSize"))
        #expect(first.triggeredBy.first == .init(file: "src/main.rs", added: false, text: "fn main() {}"))
        #expect(first.triggeredBy.contains(.init(file: "src/main.rs", added: true, text: "    MinimalBrowser::Open(\"www.google.at\").show(WindowSize::FullWidth);")))
        let full = WishHover(s.blocks[2].hover)
        #expect(full.reason.hasPrefix("WindowSize::FullWidth: You asked for a full-width window."), "bold and code marks are gone")
    }

    @Test func aHoverWithoutAReasonHasNone() {
        let h = WishHover("✎ **yours**\n\n**Triggered by your change**\n```diff\na.rs: +x\n```")
        #expect(h.reason.isEmpty && h.triggeredBy == [.init(file: "a.rs", added: true, text: "x")])
    }
}

struct WishCycleTests {
    @Test func theTriggersAreYourAddedLinesWithAWordInThem() throws {
        let c = try tip()
        #expect(c.triggers.map(\.text) == ["HalfWidth,", "Self {", "url: url.to_owned(),"], "removed lines and a bare } are not triggers")
        #expect(c.triggers.allSatisfy { $0.file == "src/browser.rs" })
        #expect(c.title.hasPrefix("I added the `WindowSize::HalfWidth` variant"))
        #expect(c.summary.hasPrefix("I added the `WindowSize::HalfWidth` variant you wrote. It gets a doc comment"))
        #expect(c.files == ["src/browser.rs", ".wish/log"] && c.lines == [12, 13, 14, 15])
    }

    @Test func noCycleWhenTheTipIsNotClaudes() {
        #expect(WishCycle(.init(cycle: nil, sha: nil, message: nil, files: nil, lines: nil)) == nil)
        #expect(WishCycle(.init(cycle: false, sha: "a", message: "m", files: nil, lines: nil)) == nil)
    }

    @Test func decodesTheDaemonsReply() throws {
        let json = #"{"cycle":true,"journal":"refs/wish/journal/main","sha":"abc","message":"cycle ok: did it\n\nbody\n\nTriggered-by:\na.rs: +let x = 1;\n","files":["a.rs"],"lines":[3]}"#
        let c = try #require(WishCycle(try JSONDecoder().decode(WishCycle.Reply.self, from: Data(json.utf8))))
        #expect((c.title, c.summary, c.triggers.count, c.lines) == ("did it", "body", 1, [3]))
        #expect(try JSONDecoder().decode(WishCycle.Reply.self, from: Data(#"{"cycle":null}"#.utf8)).cycle == nil)
    }
}

struct WishMarksTests {
    @Test func oneQuietMarkPerLine() throws {
        let f = try file(try state("wish-filestate-browser"), cycle: try tip())
        #expect(f.triggerLines == [16, 28, 29], "HalfWidth, and the two lines of the reformatted constructor are yours")
        #expect([0, 1, 11, 12, 16, 17].map { f.mark($0) } == [.generated, .yours, .prototype, .fresh, .trigger, .generated])
        #expect(try file(try state("wish-filestate-browser")).mark(12) == .generated, "no cycle, no solid blue")
    }

    @Test func theWhyReplacesTheBlameAtTheCursor() throws {
        let f = try file(try state("wish-filestate-browser"), cycle: try tip())
        #expect(f.why(16) == "✎ yours · triggered the last cycle")
        #expect(f.why(12) == "⚙ last cycle · because of “HalfWidth,”")
        #expect(f.why(0) == "⚙ generated · cycle ok · 3 weeks ago · prototype")
        #expect(f.why(1) == "✎ yours")
        #expect(f.why(11)?.hasPrefix("⚙ generated · cycle ok") == true)
    }

    @Test func namesToBeGeneratedShowAtTheEndOfTheLineInsteadOfTheWhy() throws {
        let f = WishFile(state: try state("wish-filestate-pending"), cycle: nil, path: "src/browser.rs", lines: try browserLines() + ["", "x", "    MinimalBrowser::reload_all();"])
        #expect(f.pendingText(66) == "✦ MinimalBrowser::reload_all" && f.pendingText(3) == nil)
        #expect(f.why(66) == nil)
    }

    @Test func aNoteSitsAtTheFirstLineOfItsBlockOrAtTheTriggerLine() throws {
        let f = try file(try state("wish-filestate-browser"), cycle: try tip())
        #expect(f.anchor(of: 40) == 33 && f.anchor(of: 33) == 33 && f.anchor(of: 16) == 16 && f.anchor(of: 1) == 0 && f.anchor(of: 3) == 3)
    }

    @Test func theNoteTellsTheReasonTheCauseAndWhereTheBlockIs() throws {
        let f = try file(try state("wish-filestate-browser"), cycle: try tip())
        let generated = f.detail(40).components(separatedBy: "\n\n")
        #expect(generated.first?.hasPrefix("⚙ **generated**") == true, "wishlang's hover leads")
        #expect(generated.last == "browser.rs · lines 34–51")
        #expect(!f.detail(40).contains("```"), "inline markdown only: fences are gone")
        #expect(f.detail(40).contains("`+ MinimalBrowser::Open"), "a diff line becomes a code span, the file dropped when it is this one")
        #expect(f.detail(11).contains("**Prototype:** still mocked"))
        let yours = f.detail(16).components(separatedBy: "\n\n")
        #expect(yours.first == "✎ **Yours**, and it triggered the last cycle" && yours.last == "Claude changed `src/browser.rs`")
        #expect(f.detail(1) == "✎ **Yours**" && f.detail(1, unsaved: true) == "✎ **Yours**, not saved yet")
        let p = WishFile(state: try state("wish-filestate-pending"), cycle: nil, path: "src/browser.rs", lines: try browserLines() + ["", "x", "    MinimalBrowser::reload_all();"])
        #expect(p.detail(66) == "✎ **Yours**\n\n✦ The next cycle will generate `MinimalBrowser::reload_all`")
    }

    @Test func aMinimapEdgeSaysWhoWroteMostOfAnItem() throws {
        let f = try file(try state("wish-filestate-browser"))
        #expect(f.edge(from: 38, to: 49) == .prototype)
        #expect(f.edge(from: 0, to: 2) == .generated)
        #expect(f.edge(from: 16, to: 16) == .yours)
    }
}

struct WishViewTests {
    @Test func eachViewHasItsKeyAndTheActiveKeyReturnsToAll() {
        #expect("agpy".compactMap(WishView.forKey) == [.all, .hideGenerated, .hidePrototype, .yoursOnly])
        #expect(WishView.forKey("z") == nil)
        #expect(WishView.all.pressed("g") == .hideGenerated)
        #expect(WishView.hideGenerated.pressed("g") == .all)
        #expect(WishView.hideGenerated.pressed("p") == .hidePrototype)
        #expect(WishView.hideGenerated.pressed("q") == .hideGenerated)
    }

    @Test func hiddenRunsJoinAcrossBlankLinesAndCarryTheReason() throws {
        let f = try file(try state("wish-filestate-browser"))
        #expect(f.runs(.all).isEmpty)
        #expect(f.runs(.hideGenerated).map { [$0.from, $0.to] } == [[0, 10], [12, 15], [17, 27], [31, 37], [50, 63]])
        #expect(f.runs(.hidePrototype).map { [$0.from, $0.to] } == [[11, 11], [38, 49]])
        #expect(f.runs(.yoursOnly).map { [$0.from, $0.to] } == [[0, 15], [17, 27], [31, 63]])
        let r = f.runs(.hidePrototype)[1]
        #expect(r.prototype && r.count == 12 && r.label.hasPrefix("prototype · 12 lines · "))
        #expect(f.runs(.hideGenerated)[0].label.hasPrefix("generated · 11 lines · I added src/browser.rs"))
    }

    @Test func hiddenRunsBecomeVeilsOnTheirFirstLine() throws {
        let f = try file(try state("wish-filestate-browser"))
        let v = f.veils(.hidePrototype)
        #expect(v.map(\.kind) == [.prototype, .prototype] && v.map { [$0.sig, $0.from, $0.to] } == [[11, 11, 11], [38, 38, 49]])
        #expect(v[1].summary?.hasPrefix("prototype · 12 lines · ") == true && v[1].hint == nil)
        #expect(f.veils(.hideGenerated).allSatisfy { $0.kind == .generated } && f.veils(.all).isEmpty)
    }

    @Test func piecesKeepTheirLinesAndHiddenRunsThatTouchOneGiveWay() {
        let piece = Veil(kind: .piece, sig: 5, from: 5, to: 9, summary: "mine")
        let touching = Veil(kind: .generated, sig: 8, from: 8, to: 12, summary: "g")
        let apart = Veil(kind: .prototype, sig: 20, from: 20, to: 22, summary: "p")
        #expect(Veils.firm(pieces: [piece], wish: [touching, apart]) == [piece, apart])
    }

    @Test func bracesStopAtWhatTheViewLeavesVisibleAndAfterEachCard() throws {
        let f = try file(try state("wish-filestate-browser"))
        let items = [CodeItem(name: "WindowSize", start: 4, end: 16), CodeItem(name: "MinimalBrowser", start: 19, end: 50),
                     CodeItem(name: "open", start: 26, end: 31, depth: 1), CodeItem(name: "pixels", start: 56, end: 63, depth: 1)]
        #expect(f.stops(items: items, view: .all) == [4, 19], "no view: the top-level items")
        // generated hidden: the items start inside generated runs, so only the lines after each card stop
        #expect(f.stops(items: items, view: .hideGenerated) == [11, 16, 28, 38], "a blank line after the last card is no stop")
        #expect(f.stops(items: items, view: .hidePrototype) == [4, 12, 19, 26, 50, 56])
    }

    @Test func nextAndPreviousStopStayPutAtTheEnds() {
        let stops = [4, 12, 19]
        #expect(Stops.next(from: 4, in: stops, forward: true) == 12 && Stops.next(from: 5, in: stops, forward: false) == 4)
        #expect(Stops.next(from: 19, in: stops, forward: true) == nil && Stops.next(from: 4, in: stops, forward: false) == nil)
    }
}

struct WishNotesTests {
    @Test func pinsFlipAndAnyNumberCanBePinned() {
        var p = WishNotes.toggled([], anchor: 4)
        p = WishNotes.toggled(p, anchor: 20)
        #expect(p == [4, 20])
        #expect(WishNotes.toggled(p, anchor: 4) == [20])
    }

    @Test func theHoveredNoteJoinsThePinnedOnesInLineOrder() {
        #expect(WishNotes.shown(pinned: [20, 4], hovered: 10) == [.init(anchor: 4, pinned: true), .init(anchor: 10, pinned: false), .init(anchor: 20, pinned: true)])
        #expect(WishNotes.shown(pinned: [4], hovered: 4) == [.init(anchor: 4, pinned: true)], "hovering a pinned note adds nothing")
        #expect(WishNotes.shown(pinned: [], hovered: nil).isEmpty)
    }

    @Test func aTallNotePushesTheNextOneDownInsteadOfCoveringIt() {
        // wanted tops 0, 40, 400; the first is 100 tall, the second 30, with an 8 gap
        #expect(WishNotes.place(wanted: [0, 40, 400], heights: [100, 30, 50], gap: 8) == [0, 108, 400])
        #expect(WishNotes.place(wanted: [], heights: [], gap: 8).isEmpty)
    }

    @Test func leavingANoteLingersBeforeItGoesAndEnteringAgainKeepsIt() {
        var h = NoteHover()
        let t0 = Date(timeIntervalSince1970: 100)
        h.enter(anchor: 4)
        #expect(h.shown(now: t0, linger: 0.3) == 4)
        h.leave(now: t0)
        #expect(h.shown(now: t0.addingTimeInterval(0.1), linger: 0.3) == 4, "still there during the linger")
        h.enter(anchor: 4)  // along the same block: it never left
        #expect(h.shown(now: t0.addingTimeInterval(1), linger: 0.3) == 4)
        h.leave(now: t0.addingTimeInterval(1))
        #expect(h.shown(now: t0.addingTimeInterval(1.4), linger: 0.3) == nil)
        h.enter(anchor: 9)
        #expect(h.shown(now: t0.addingTimeInterval(2), linger: 0.3) == 9, "another block replaces it at once")
    }
}

struct WishTuningTests {
    @Test func wish() {
        typealias T = Tuning.Wish
        #expect([T.stripeX, T.stripeW, T.generatedAlpha, T.freshAlpha, T.prototypeAlpha, T.dot, T.dotX] == [18, 2, 0.3, 0.9, 0.5, 5, 16.5])
        #expect([T.hitFrom, T.hitTo, T.pendingAlpha, T.pendingTrail] == [15, 24, 0.8, 12])
        #expect([T.noteWidth, T.noteInsetH, T.noteInsetV, T.noteGap, T.noteEdge, T.notePinnedEdge, T.notePinnedAlpha] == [340, 16, 10, 8, 1, 2, 0.6])
        #expect([T.noteFontSize, T.noteLineSpacing, T.linger, T.statusW, T.stateDelay] == [12, 2, 0.3, 420, 0.3])
    }
}
