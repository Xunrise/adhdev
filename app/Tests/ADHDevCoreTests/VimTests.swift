import Testing
@testable import ADHDevCore

/// Keys as text: `<Esc>` `<CR>` `<BS>` `<C-d>`; anything else is one character key.
private func keys(_ s: String) -> [Vim.Key] {
    var out: [Vim.Key] = []
    var rest = Substring(s)
    while let c = rest.first {
        if c == "<", let close = rest.firstIndex(of: ">") {
            let name = rest[rest.index(after: rest.startIndex)..<close]
            switch name {
            case "Esc": out.append(.escape)
            case "CR": out.append(.enter)
            case "BS": out.append(.backspace)
            default: if name.hasPrefix("C-"), let k = name.last { out.append(.ctrl(k)) }
            }
            rest = rest[rest.index(after: close)...]
        } else {
            out.append(.char(c))
            rest = rest.dropFirst()
        }
    }
    return out
}

private func run(_ vim: inout Vim, _ s: String) -> [Vim.Command] {
    keys(s).flatMap { vim.handle($0).commands }
}

struct VimTests {
    @Test func startsInNormalMode() {
        let v = Vim()
        #expect(v.mode == .normal && v.status == "" && v.pending == "")
    }

    @Test func plainMotions() {
        var v = Vim()
        #expect(run(&v, "hjklwb") == [.move(.left, count: 1), .move(.down, count: 1), .move(.up, count: 1), .move(.right, count: 1),
                                      .move(.wordForward, count: 1), .move(.wordBack, count: 1)])
        #expect(run(&v, "0^$") == [.move(.lineStart, count: 1), .move(.firstNonBlank, count: 1), .move(.lineEnd, count: 1)])
        #expect(run(&v, "{}") == [.move(.itemPrev, count: 1), .move(.itemNext, count: 1)])
    }

    @Test func countsMultiplyMotions() {
        var v = Vim()
        #expect(run(&v, "5j") == [.move(.down, count: 5)])
        #expect(run(&v, "12w") == [.move(.wordForward, count: 12)])
        #expect(run(&v, "10l") == [.move(.right, count: 10)], "0 continues a count")
        #expect(run(&v, "0") == [.move(.lineStart, count: 1)], "0 alone is a motion")
        #expect(v.count == nil, "a count is spent by its command")
    }

    @Test func pendingKeysShowAndEscapeClearsThem() {
        var v = Vim()
        _ = run(&v, "3g")
        #expect(v.pending == "3g")
        #expect(run(&v, "<Esc>").isEmpty && v.pending == "")
        _ = run(&v, "z")
        #expect(v.pending == "z")
    }

    @Test func topAndBottom() {
        var v = Vim()
        #expect(run(&v, "gg") == [.move(.line(1), count: 1)])
        #expect(run(&v, "7gg") == [.move(.line(7), count: 1)])
        #expect(run(&v, "G") == [.move(.lastLine, count: 1)])
        #expect(run(&v, "42G") == [.move(.line(42), count: 1)])
    }

    @Test func itemPairs() {
        var v = Vim()
        #expect(run(&v, "[[") == [.move(.itemPrev, count: 1)])
        #expect(run(&v, "2]]") == [.move(.itemNext, count: 2)])
    }

    @Test func anUnknownPairIsDropped() {
        var v = Vim()
        #expect(run(&v, "gx").isEmpty && v.pending == "")
        #expect(run(&v, "j") == [.move(.down, count: 1)])
    }

    @Test func screenAndScroll() {
        var v = Vim()
        #expect(run(&v, "HML") == [.screen(.top), .screen(.middle), .screen(.bottom)])
        #expect(run(&v, "zzztzb") == [.align(.center), .align(.top), .align(.bottom)])
        #expect(run(&v, "<C-d><C-u><C-f><C-b>") == [.scroll(.halfDown, count: 1), .scroll(.halfUp, count: 1), .scroll(.pageDown, count: 1), .scroll(.pageUp, count: 1)])
        #expect(run(&v, "3<C-d>") == [.scroll(.halfDown, count: 3)])
    }

    @Test func insertModeHandsKeysBack() {
        var v = Vim()
        #expect(run(&v, "i") == [.insert(.before)] && v.mode == .insert && v.status == "-- INSERT --")
        let typed = v.handle(.char("x"))
        #expect(typed.commands.isEmpty && !typed.consumed)
        #expect(!v.handle(.enter).consumed && !v.handle(.backspace).consumed)
        #expect(!v.handle(.ctrl("d")).consumed, "⌃d is the editor's in insert mode")
        let esc = v.handle(.escape)
        #expect(esc.commands == [.leaveInsert] && esc.consumed && v.mode == .normal)
    }

    @Test func controlBracketLeavesInsertToo() {
        var v = Vim()
        _ = run(&v, "a")
        #expect(v.handle(.ctrl("[")).commands == [.leaveInsert])
    }

    @Test func everyWayIntoInsert() {
        var v = Vim()
        for (k, at) in [("i", Vim.InsertAt.before), ("a", .after), ("I", .lineStart), ("A", .lineEnd), ("o", .below), ("O", .above)] {
            #expect(run(&v, k) == [.insert(at)])
            _ = run(&v, "<Esc>")
        }
    }

    @Test func normalModeSwallowsOtherKeys() {
        var v = Vim()
        let r = v.handle(.char("q"))
        #expect(r.consumed && r.commands.isEmpty)
        #expect(v.handle(.enter).consumed && v.handle(.ctrl("x")).consumed)
    }

    @Test func visualLine() {
        var v = Vim()
        #expect(run(&v, "V") == [.enterVisualLine] && v.mode == .visualLine && v.status == "-- VISUAL LINE --")
        #expect(run(&v, "3jG") == [.move(.down, count: 3), .move(.lastLine, count: 1)])
        #expect(run(&v, "i").isEmpty, "no insert from a selection")
        #expect(run(&v, "y") == [.yankSelection, .leaveVisual] && v.mode == .normal)
        _ = run(&v, "V")
        #expect(run(&v, "<Esc>") == [.leaveVisual] && v.mode == .normal)
        _ = run(&v, "v")
        #expect(run(&v, "V") == [.leaveVisual], "V again leaves")
    }

    @Test func yankLines() {
        var v = Vim()
        #expect(run(&v, "yy") == [.yankLines(1)])
        #expect(run(&v, "3yy") == [.yankLines(3)])
        #expect(run(&v, "yj").isEmpty && v.pending == "")
    }

    // MARK: Prompts

    @Test func searchPromptRunsAndRepeats() {
        var v = Vim()
        _ = run(&v, "/fo")
        #expect(v.prompt?.line == "/fo" && v.status == "/fo")
        _ = run(&v, "<BS>o")
        #expect(v.prompt?.text == "fo")
        #expect(run(&v, "<CR>") == [.search("fo", forward: true)] && v.prompt == nil)
        #expect(run(&v, "n") == [.search("fo", forward: true)])
        #expect(run(&v, "N") == [.search("fo", forward: false)])
    }

    @Test func nWithoutASearchSaysSo() {
        var v = Vim()
        #expect(run(&v, "n").isEmpty)
        #expect(v.message == "E35: No previous regular expression" && v.status == v.message)
        _ = run(&v, "j")
        #expect(v.message == nil)
    }

    @Test func escapeAndEmptyBackspaceCancelAPrompt() {
        var v = Vim()
        _ = run(&v, "/ab<Esc>")
        #expect(v.prompt == nil && v.lastSearch == nil)
        _ = run(&v, ":<BS>")
        #expect(v.prompt == nil)
        _ = run(&v, "/<CR>")
        #expect(v.lastSearch == nil, "an empty pattern searches nothing")
    }

    @Test func promptKeysAreNotMotions() {
        var v = Vim()
        #expect(run(&v, "/jk") .isEmpty && v.prompt?.text == "jk")
    }

    @Test func colonNumberGoesToALine() {
        var v = Vim()
        #expect(run(&v, ":42<CR>") == [.move(.line(42), count: 1)])
        #expect(run(&v, ":0<CR>") == [.move(.line(1), count: 1)])
    }

    @Test func exCommands() {
        var v = Vim()
        for (text, ex) in [("w", Vim.Ex.write), ("wa", .writeAll), ("q", .quit), ("q!", .quitForce), ("wq", .writeQuit), ("x", .exit), ("e!", .reload)] {
            #expect(run(&v, ":\(text)<CR>") == [.ex(ex)], "\(text)")
        }
    }

    @Test func parseExIgnoresColonsAndSpaces() {
        #expect(Vim.parseEx(":w") == .write)
        #expect(Vim.parseEx("  wq ") == .writeQuit)
        #expect(Vim.parseEx("write") == .write)
        #expect(Vim.parseEx("7") == .line(7))
        #expect(Vim.parseEx("nope") == .unknown("nope"))
    }

    @Test func anUnknownExCommandSaysSo() {
        var v = Vim()
        #expect(run(&v, ":nope<CR>").isEmpty)
        #expect(v.message == "E492: Not an editor command: nope")
    }

    // MARK: Leader

    private static let leader = [
        Vim.LeaderEntry("w", "write"),
        Vim.LeaderEntry("v", "view", children: [.init("a", "all"), .init("g", "generated")]),
    ]

    @Test func leaderListsItsKeysAndRuns() {
        var v = Vim(leader: Self.leader)
        #expect(run(&v, " ").isEmpty && v.pending == "␣")
        #expect(v.hints.map(\.key) == ["w", "v"] && v.hints.map(\.label) == ["write", "view…"])
        #expect(run(&v, "w") == [.leader(["w"])] && v.pending == "" && v.leaderPath == nil)
    }

    @Test func leaderNestsAndShowsTheNextLevel() {
        var v = Vim(leader: Self.leader)
        _ = run(&v, " v")
        #expect(v.pending == "␣v" && v.hints.map(\.key) == ["a", "g"])
        #expect(run(&v, "g") == [.leader(["v", "g"])] && v.leaderPath == nil)
    }

    @Test func leaderCancelsOnEscapeOrAnUnknownKey() {
        var v = Vim(leader: Self.leader)
        _ = run(&v, " <Esc>")
        #expect(v.leaderPath == nil)
        #expect(run(&v, " z").isEmpty && v.leaderPath == nil)
        #expect(run(&v, "j") == [.move(.down, count: 1)], "back to normal")
    }

    /// ␣r is Review and ␣rn rename: ␣r waits for its next key, and runs when that is not n, or when none comes.
    @Test func aBoundLeaderKeyWithChildrenWaitsThenRuns() {
        let table = [Vim.LeaderEntry("r", "review", children: [.init("n", "rename")], bound: true), Vim.LeaderEntry("t", "type", children: [.init("r", "rust")])]
        var v = Vim(leader: table)
        #expect(run(&v, " r").isEmpty && v.leaderWaiting && v.pending == "␣r")
        #expect(run(&v, "n") == [.leader(["r", "n"])])
        _ = run(&v, " r")
        #expect(v.leaderTimedOut().commands == [.leader(["r"])] && v.leaderPath == nil)
        #expect(run(&v, " rj") == [.leader(["r"])], "another key runs it")
        #expect(run(&v, " r<Esc>").isEmpty && v.leaderPath == nil, "Esc drops it")
        // A group without an action of its own still just waits.
        _ = run(&v, " t")
        #expect(!v.leaderWaiting && v.leaderTimedOut().commands.isEmpty && v.leaderPath == ["t"])
    }

    @Test func askPutsAQuestionOnTheCommandLine() {
        var v = Vim()
        v.ask("rename x → ", text: "x")
        #expect(v.status == "rename x → x")
        #expect(run(&v, "<BS>yz<CR>") == [.answer("yz")] && v.prompt == nil)
        v.ask("rename x → ", text: "x")
        #expect(run(&v, "<Esc>").isEmpty && v.prompt == nil)
    }

    @Test func spaceDoesNothingWithoutALeaderTable() {
        var v = Vim()
        _ = run(&v, " ")
        #expect(v.leaderPath == nil)
    }

    @Test func leaderWorksInVisualLineToo() {
        var v = Vim(leader: Self.leader)
        _ = run(&v, "V ")
        #expect(run(&v, "w") == [.leader(["w"])] && v.mode == .visualLine)
    }

    // MARK: Registered pairs

    @Test func registeredPairsComeOutAndOthersAreStillDropped() {
        var v = Vim()
        v.pairs = ["za", "gr"]
        #expect(run(&v, "za") == [.pair("z", "a")])
        #expect(run(&v, "gr") == [.pair("g", "r")])
        #expect(run(&v, "zq").isEmpty && v.pending == "")
        #expect(run(&v, "zz") == [.align(.center)], "built-in pairs win")
    }

    @Test func aPairMayEndInADigitSoTheZoomKeysWork() {
        var v = Vim()
        v.pairs = ["z1", "z4", "zM"]
        #expect(run(&v, "z1") == [.pair("z", "1")] && run(&v, "z4") == [.pair("z", "4")] && run(&v, "zM") == [.pair("z", "M")])
        #expect(run(&v, "3z1") == [.pair("z", "1")] && v.count == nil, "a count before the pair is spent")
    }

    @Test func finishingVisualLeavesIt() {
        var v = Vim()
        _ = run(&v, "V")
        v.finishVisual()
        #expect(v.mode == .normal)
    }

    // MARK: Bars

    @Test func hintsFollowTheMode() {
        var v = Vim()
        #expect(v.hints.contains { $0.key == "/" })
        _ = run(&v, "i")
        #expect(v.hints.map(\.label) == ["normal mode"])
        _ = run(&v, "<Esc>V")
        #expect(v.hints.contains { $0.key == "y" })
        _ = run(&v, "<Esc>:")
        #expect(v.hints.map(\.key) == ["↵", "Esc"])
    }
}
