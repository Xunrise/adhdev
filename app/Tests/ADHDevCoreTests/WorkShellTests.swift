import Foundation
import Testing
@testable import ADHDevCore

struct WorkShellTests {
    @Test func modesHaveTheirKeys() {
        #expect(WorkMode.forLeader("p") == .plan && WorkMode.forLeader("c") == .code && WorkMode.forLeader("r") == .review)
        #expect(WorkMode.forLeader("x") == nil)
        #expect(WorkMode.forDigit(1) == .plan && WorkMode.forDigit(3) == .review && WorkMode.forDigit(4) == nil && WorkMode.forDigit(0) == nil)
    }

    @Test func aTicketOpensInCodeUntilTold() {
        var w = Workspace()
        #expect(w.mode(of: "A-1") == .code)
        w.setMode(.review, for: "A-1")
        #expect(w.mode(of: "A-1") == .review && w.mode(of: "A-2") == .code)
    }

    @Test func eachTicketAndModeRestoresItsOwnPlace() {
        var w = Workspace()
        let files = ["src/a.rs", "src/b.rs"]
        w.save(WorkState(file: "src/a.rs", scroll: 120, cursor: 40, line: 3), ticket: "A-1", mode: .code)
        w.save(WorkState(file: "src/b.rs", scroll: 0, cursor: 5, line: 0), ticket: "A-1", mode: .review)
        w.save(WorkState(file: "src/b.rs", scroll: 9, cursor: 1, line: 0), ticket: "A-2", mode: .code)
        #expect(w.restore(ticket: "A-1", mode: .code, files: files)?.scroll == 120)
        #expect(w.restore(ticket: "A-1", mode: .review, files: files)?.file == "src/b.rs")
        #expect(w.restore(ticket: "A-2", mode: .code, files: files)?.cursor == 1)
        #expect(w.restore(ticket: "A-2", mode: .review, files: files) == nil)
        #expect(w.restore(ticket: "A-3", mode: .code, files: files) == nil)
    }

    @Test func aSavedFileThatIsGoneRestoresNothing() {
        var w = Workspace()
        w.save(WorkState(file: "src/gone.rs"), ticket: "A-1", mode: .code)
        #expect(w.restore(ticket: "A-1", mode: .code, files: ["src/a.rs"]) == nil)
        #expect(w.state(ticket: "A-1", mode: .code)?.file == "src/gone.rs")
    }

    @Test func enteringMovesATicketToTheFrontOnce() {
        var w = Workspace()
        for t in ["A-1", "A-2", "A-3", "A-1"] { w.enter(t) }
        #expect(w.mru == ["A-1", "A-3", "A-2"])
    }

    @Test func visitedModesAreRemembered() {
        var w = Workspace()
        w.enter("A-1")
        #expect(w.visitedModes("A-1") == [.code])
        w.setMode(.plan, for: "A-1")
        #expect(w.visitedModes("A-1") == [.code, .plan])
        #expect(w.visitedModes("A-2").isEmpty)
    }

    @Test func theSwitcherListsWorkedOnTicketsThenRecentOnes() throws {
        let s = try #require(Switcher.open(current: "A-2", mru: ["A-2", "A-1"], recent: ["A-4", "A-1", "A-5"]))
        #expect(s.items == ["A-2", "A-1", "A-4", "A-5"])
        #expect(s.selected == "A-1")
    }

    @Test func theSwitcherHasNothingToSwitchToWithOneTicket() {
        #expect(Switcher.open(current: "A-1", mru: ["A-1"], recent: ["A-1"]) == nil)
        #expect(Switcher.open(current: nil, mru: [], recent: []) == nil)
    }

    @Test func theSwitcherWrapsBothWaysAndIsCapped() throws {
        var s = try #require(Switcher.open(current: "A-1", mru: [], recent: ["A-2", "A-3"]))
        s.advance(by: 1); #expect(s.selected == "A-3")
        s.advance(by: 1); #expect(s.selected == "A-1")
        s.advance(by: -1); #expect(s.selected == "A-3")
        let many = try #require(Switcher.open(current: "K-0", mru: [], recent: (1...20).map { "K-\($0)" }))
        #expect(many.items.count == Tuning.Shell.switcherLimit)
    }

    @Test func aBoardRecentWithoutACurrentTicketStillOpens() throws {
        let s = try #require(Switcher.open(current: nil, mru: [], recent: ["A-1", "A-2"]))
        #expect(s.items == ["A-1", "A-2"] && s.selected == "A-1")
        #expect(Switcher.open(current: nil, mru: [], recent: ["A-1"])?.selected == "A-1")
    }

    @Test func lastFocusNamesTheModeFileAndLine() {
        var w = Workspace()
        #expect(w.lastFocus("A-1") == "Last: code, nothing open yet")
        w.save(WorkState(file: "src/deep/lib.rs", line: 41), ticket: "A-1", mode: .code)
        #expect(w.lastFocus("A-1") == "Last: code · lib.rs, line 42")
        w.setMode(.plan, for: "A-1")
        #expect(w.lastFocus("A-1") == "Last: planning")
    }
}
