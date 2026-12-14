import Testing
@testable import ADHDevCore

struct KeyMapTests {
    @Test func parsesTheFourKinds() {
        #expect(KeyMap.Spec("␣h") == .leader(["h"]))
        #expect(KeyMap.Spec("␣wa") == .leader(["w", "a"]))
        #expect(KeyMap.Spec("za") == .pair("z", "a"))
        #expect(KeyMap.Spec("gr") == .pair("g", "r"))
        #expect(KeyMap.Spec("-") == .normal("-"))
        #expect(KeyMap.Spec("⌃o") == .ctrl("o"))
        #expect(KeyMap.Spec("⌘t") == .command("t"))
        #expect(KeyMap.Spec("wa") == nil)
    }

    @Test func leaderEntriesFollowTheDesignOrderAndNestGroups() {
        var m = KeyMap()
        m.bind("␣wa", label: "all code")
        m.bind("␣r", label: "review")
        m.bind("␣h", label: "who wrote it")
        m.group("␣w", label: "wish view")
        m.bind("␣x", label: "later")
        #expect(m.leader.map(\.key) == ["h", "w", "r", "x"])
        let w = m.leader.first { $0.key == "w" }
        #expect(w?.label == "wish view")
        #expect(w?.children.map(\.key) == ["a"])
        #expect(m.whichKey(after: []).map(\.label) == ["who wrote it", "wish view…", "review", "later"])
        #expect(m.whichKey(after: ["w"]).map(\.key) == ["a"])
    }

    @Test func mergedAndHiddenWhichKeyEntries() {
        var m = KeyMap()
        m.bind("␣p", label: "plan", whichKey: .merged(key: "p c r", label: "plan code review"))
        m.bind("␣c", label: "code", whichKey: .hidden)
        m.bind("␣r", label: "review", whichKey: .hidden)
        let keys = m.whichKey(after: [])
        #expect(keys.count == 1)
        #expect(keys[0].key == "p c r")
    }

    @Test func aKeyWithAnActionAndLongerKeysIsBoundAGroupIsNot() {
        var m = KeyMap()
        m.bind("␣r", label: "review")
        m.bind("␣rn", label: "rename")
        m.group("␣t", label: "file type")
        m.bind("␣tr", label: "Rust")
        #expect(m.leader.first { $0.key == "r" }?.bound == true)
        #expect(m.leader.first { $0.key == "t" }?.bound == false)
        #expect(m.whichKey(after: ["r"]).map(\.label) == ["rename"])
    }

    @Test func pairsAndUnbinding() {
        var m = KeyMap()
        m.bind("za", label: "unblur")
        m.bind("gr", label: "lanes")
        #expect(m.pairs == ["za", "gr"])
        m.unbind("za")
        #expect(m.pairs == ["gr"])
        #expect(!m.isBound("za"))
    }

    @Test func rebindingReplacesInPlace() {
        var m = KeyMap()
        m.bind("zR", label: "all sharp", hint: .init("zR", "all sharp", order: 30))
        m.bind("zR", label: "summaries", hint: .init("zM", "summaries", order: 30))
        #expect(m.hints(visual: false).filter { $0.key.hasPrefix("z") }.map(\.key) == ["zM"])
    }

    @Test func hintsMergeByOrderAndEndWithMoreOnlyWhenALeaderExists() {
        var m = KeyMap()
        #expect(m.hints(visual: false).map(\.key) == ["hjkl w b", "i a o", "{ }", "V", "/"])
        m.bind("za", label: "unblur", hint: .init("za", "unblur", order: 10))
        m.bind("m", label: "clue", hint: .init("m", "clue", order: 98), visualHint: .init("m", "clue from the lines", order: 30))
        m.bind("␣h", label: "who")
        #expect(m.hints(visual: false).map(\.key) == ["hjkl w b", "za", "i a o", "{ }", "V", "/", "m", "␣"])
        #expect(m.hints(visual: true).map(\.key) == ["j k { } G", "m", "y", "Esc"])
    }
}
