import Testing
@testable import ADHDevCore

@Suite struct ContentMemoTests {
    @Test func sameTextIsAHit() {
        let memo = ContentMemo()
        var made = 0
        func ask() -> Int { memo.value("k|a.rs", "fn a() {}") { made += 1; return 7 } }
        #expect(ask() == 7)
        #expect(ask() == 7)
        #expect(made == 1)
    }

    @Test func changedTextIsAMiss() {
        let memo = ContentMemo()
        memo.store("k|a.rs", "one", 1)
        #expect(memo.cached("k|a.rs", "one") == 1)
        #expect(memo.cached("k|a.rs", "two") as Int? == nil)
        #expect(memo.value("k|a.rs", "two") { 2 } == 2)
        #expect(memo.cached("k|a.rs", "one") as Int? == nil)
    }

    @Test func clearForgetsOnlyThePrefix() {
        let memo = ContentMemo()
        memo.store("tokens|a.rs", "t", 1)
        memo.store("tokens|b.rs", "t", 2)
        memo.store("hints|a.rs", "t", 3)
        memo.clear(prefix: "tokens|")
        #expect(memo.cached("tokens|a.rs", "t") as Int? == nil)
        #expect(memo.cached("tokens|b.rs", "t") as Int? == nil)
        #expect(memo.cached("hints|a.rs", "t") == 3)
    }

    @Test func aWrongTypeIsAMiss() {
        let memo = ContentMemo()
        memo.store("k", "t", "text")
        #expect(memo.cached("k", "t") as Int? == nil)
    }
}
