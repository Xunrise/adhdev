import Foundation
import Testing
@testable import ADHDevCore

struct ThreadReaderTests {
    private func turn(_ id: Int, _ reply: String = "hi") -> Turn {
        let json = #"{"id":\#(id),"session":null,"kind":"user","started":"2026-12-02T10:00:00Z","ended":null,"prompt":"p","reply":"\#(reply)","tools":[],"stop_reason":null,"error":null,"round":null}"#
        return try! Board.decoder.decode(Turn.self, from: Data(json.utf8))
    }

    @Test func mergingAPageKeepsOldestFirstWithoutDuplicates() {
        let merged = ThreadPaging.merge([turn(3), turn(4)], with: [turn(4, "new"), turn(2), turn(1)])
        #expect(merged.map(\.id) == [1, 2, 3, 4])
        #expect(merged.last?.reply == "new")
    }

    @Test func searchIgnoresCaseAndBlankMatchesAll() {
        let m = Conversation.message(from: turn(1, "Date Picker works"))
        #expect(ThreadSearch.matches(m, "picker"))
        #expect(!ThreadSearch.matches(m, "zebra"))
        #expect(ThreadSearch.matches(m, "  "))
    }

    @Test func dayLabels() {
        #expect(ThreadHistory.dayLabel("2026-12-02", today: "2026-12-02") == "Today")
        #expect(ThreadHistory.dayLabel("2026-12-01", today: "2026-12-02") == "Yesterday")
        #expect(ThreadHistory.dayLabel("2026-11-20", today: "2026-12-02") == "2026-11-20")
    }
}
