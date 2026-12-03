import Foundation
import Testing
@testable import ADHDevCore

struct FightKeysTests {
    func permission(_ kinds: [String]) -> Permission {
        let opts = kinds.map { #"{"optionId":"\#($0)-id","name":"\#($0)","kind":"\#($0)"}"# }.joined(separator: ",")
        return try! JSONDecoder().decode(Permission.self, from: Data(#"{"title":"Run ls","options":[\#(opts)]}"#.utf8))
    }

    @Test func yAnForNPickTheMatchingOption() {
        let p = permission(["allow_once", "allow_always", "reject_once"])
        func pick(_ k: Character) -> String? { PermissionKeys.option(for: k, in: p, state: .needs, inputEmpty: true)?.optionId }
        #expect(pick("y") == "allow_once-id" && pick("a") == "allow_always-id" && pick("n") == "reject_once-id")
        #expect(pick("Y") == "allow_once-id" && pick("x") == nil)
    }

    @Test func rejectFallsBackToAlwaysAndMissingOptionsPickNothing() {
        let p = permission(["allow_once", "reject_always"])
        #expect(PermissionKeys.option(for: "n", in: p, state: .needs, inputEmpty: true)?.optionId == "reject_always-id")
        #expect(PermissionKeys.option(for: "a", in: p, state: .needs, inputEmpty: true) == nil)
    }

    @Test func keysOnlyActWhenTheInputIsEmptyAndTheBossNeedsYou() {
        let p = permission(["allow_once", "allow_always", "reject_once"])
        #expect(PermissionKeys.option(for: "y", in: p, state: .needs, inputEmpty: false) == nil)
        for s in [SessionState.working, .turn, .ended, .solo, .starting] {
            #expect(PermissionKeys.option(for: "y", in: p, state: s, inputEmpty: true) == nil, "\(s)")
        }
        #expect(PermissionKeys.option(for: "y", in: nil, state: .needs, inputEmpty: true) == nil)
    }

    @Test func escapeUnwindsOneLayerAtATime() {
        typealias E = EscapeLayer
        #expect(E.next(searchOpen: true, answerPinned: true, reading: true) == .closeSearch)
        #expect(E.next(searchOpen: false, answerPinned: true, reading: true) == .clearAnswer)
        #expect(E.next(searchOpen: false, answerPinned: false, reading: true) == .exitReading)
        #expect(E.next(searchOpen: false, answerPinned: false, reading: false) == .leave)
    }
}
