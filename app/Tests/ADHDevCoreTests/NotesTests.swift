import Foundation
import Testing
@testable import ADHDevCore

private func note(by: String = "you", pinned: Bool = false, suggested: Bool = false) -> Note {
    let o: [String: Any] = ["id": 1, "key": "K", "title": "T", "lines": [Any](), "was": [Any](), "pinned": pinned, "suggested": suggested,
                            "away": false, "by": by, "created": "t"]
    return try! JSONDecoder().decode(Note.self, from: JSONSerialization.data(withJSONObject: o))
}

struct NotesTests {
    @Test func labelsSayWhoAndWhere() {
        #expect(note(pinned: true).label == "Pinned by you")
        #expect(note(by: "claude", pinned: true).label == "Claude's idea, pinned by you")
        #expect(note(by: "claude", suggested: true).label == "Claude suggests")
        #expect(note().label == "You")
    }

    @Test func marksHaveGlyphs() {
        #expect([Note.Line(text: "", mark: "ok"), Note.Line(text: "", mark: "open"), Note.Line(text: "")].map(\.glyph) == ["✓", "?", "·"])
    }

    @Test func anEmptiedTitleRevertsAndAnUnchangedOneIsNotACommit() {
        #expect(NoteEdit.commitTitle(old: "Fast", new: "  ") == nil)
        #expect(NoteEdit.commitTitle(old: "Fast", new: "Fast") == nil)
        #expect(NoteEdit.commitTitle(old: "", new: " Faster ") == "Faster")
    }

    @Test func anEmptiedLineIsRemovedAndAnEditedOneKeepsItsMark() {
        let l = [Note.Line(text: "a", mark: "ok"), Note.Line(text: "b")]
        #expect(NoteEdit.commitLine(l, 0, "") == [Note.Line(text: "b")])
        #expect(NoteEdit.commitLine(l, 0, " a2 ") == [Note.Line(text: "a2", mark: "ok"), Note.Line(text: "b")])
        #expect(NoteEdit.commitLine(l, 5, "x") == l)
    }

    @Test func addingALineIgnoresEmptyText() {
        #expect(NoteEdit.addLine([], " ").isEmpty)
        #expect(NoteEdit.addLine([Note.Line(text: "a")], "b").map(\.text) == ["a", "b"])
    }

    @Test func closingKeepsATypedTitleAndDropsOnlyAnUntitledNote() {
        #expect(NoteEdit.close(draft: " Typed ", stored: "") == .commit("Typed"))
        #expect(NoteEdit.close(draft: "", stored: "") == .dismiss)
        #expect(NoteEdit.close(draft: "  ", stored: "") == .dismiss)
        #expect(NoteEdit.close(draft: "", stored: "Fast") == .keep)
        #expect(NoteEdit.close(draft: "Fast", stored: "Fast") == .keep)
    }
}
