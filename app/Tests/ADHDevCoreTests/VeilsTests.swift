import Testing
@testable import ADHDevCore

struct VeilStateTests {
    @Test func runsAreBlurredUntilTheReaderTurnsThemSharp() {
        var s = VeilState()
        #expect(s.isBlurred(start: 4))
        s.toggle(start: 4)
        #expect(!s.isBlurred(start: 4) && s.isBlurred(start: 5))
        s.toggle(start: 4)
        #expect(s.isBlurred(start: 4))
    }

    @Test func aPieceJustMadeStaysBlurred() {
        var s = VeilState()
        s.toggle(start: 4)
        s.blur(start: 4)
        #expect(s.isBlurred(start: 4))
    }
}
