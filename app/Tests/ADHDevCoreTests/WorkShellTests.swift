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

    @Test func noTaskIsAUnitWithItsOwnPlacePerMode() {
        var w = Workspace()
        #expect(w.mode(of: NoTask.unit) == .code)
        w.save(WorkState(file: "a.rs", line: 4), ticket: NoTask.unit, mode: .code)
        w.save(WorkState(file: "b.rs"), ticket: NoTask.unit, mode: .review)
        w.save(WorkState(file: "c.rs"), ticket: "A-1", mode: .code)
        #expect(w.restore(ticket: NoTask.unit, mode: .code, files: ["a.rs", "b.rs"])?.line == 4)
        #expect(w.restore(ticket: NoTask.unit, mode: .review, files: ["a.rs", "b.rs"])?.file == "b.rs")
        w.enter(NoTask.unit)
        #expect(w.mru == [NoTask.unit] && w.lastFocus(NoTask.unit) == "Last: code · a.rs, line 5")
    }

    @Test func noTaskExploresTheRepoOfTheMostRecentProjectThatHasOne() {
        func p(_ n: String, _ repo: String?) -> ProjectInfo { ProjectInfo(name: n, repo: repo, repoPath: repo.map { "/r/" + $0 }) }
        let projects = [p("a", "ra"), p("b", nil), p("c", "rc")]
        #expect(NoTask.repo(recentProjects: ["b", "c", "a"], projects: projects) == "rc")
        #expect(NoTask.repo(recentProjects: ["zzz"], projects: projects) == "ra")
        #expect(NoTask.repo(recentProjects: [], projects: projects) == "ra")
        #expect(NoTask.repo(recentProjects: ["b"], projects: [p("b", nil)]) == nil)
        #expect(NoTask.key(repo: "ra") == "repo:ra")
    }

    @Test func noTaskIsOfferedByTheSwitcherAfterTheTickets() throws {
        let s = try #require(Switcher.open(current: "A-1", mru: ["A-1"], recent: ["A-2", NoTask.unit]))
        #expect(s.items == ["A-1", "A-2", NoTask.unit])
    }

    @Test func tilesFitOnlyWhenTheWindowIsWideEnough() {
        // 6 tiles: 5 × 290 + 320 + 5 × 10 gaps = 1820, plus 36 padding and 48 margin.
        #expect(Switcher.tilesFit(count: 6, width: 1904))
        #expect(!Switcher.tilesFit(count: 6, width: 1903))
        #expect(Switcher.tilesFit(count: 2, width: 704))
        #expect(!Switcher.tilesFit(count: 3, width: 1003))
        #expect(Switcher.tilesFit(count: 0, width: 0))
    }

    @Test func theRepoPickerListsAutomaticThenProjectsWithARepoThenFolder() {
        let a = ProjectInfo(name: "Alpha", repo: "alpha", repoPath: "/r/alpha")
        let none = ProjectInfo(name: "Inbox")
        let half = ProjectInfo(name: "Half", repo: "half")   // no path: nothing to open
        var p = RepoPicker.open(projects: [none, a, half], current: nil)
        #expect(p.items == [.automatic, .project(name: "Alpha", repo: "alpha", path: "/r/alpha"), .folder])
        #expect(p.selected == .automatic)
        p.move(by: 1); #expect(p.selected.choice == "alpha")
        p.move(by: 5); #expect(p.selected == .folder)
        p.move(by: -9); #expect(p.selected == .automatic)
        #expect(RepoPicker.open(projects: [a], current: "alpha").selected.choice == "alpha")
        #expect(RepoPicker.label("/Users/me/code/x") == "x" && RepoPicker.label("alpha") == "alpha")
    }
}
