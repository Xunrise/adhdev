import Foundation

/// y / a / n answer a permission request from the keyboard.
public enum PermissionKeys {
    /// The option a key picks: y allows once, a allows always, n rejects (once, else always). Nil unless the input
    /// is empty, the boss needs you and the key maps to an option the request offers.
    public static func option(for key: Character, in permission: Permission?, state: SessionState, inputEmpty: Bool) -> PermissionOption? {
        guard inputEmpty, state == .needs, let permission else { return nil }
        let wanted: [String]
        switch key.lowercased() {
        case "y": wanted = ["allow_once"]
        case "a": wanted = ["allow_always"]
        case "n": wanted = ["reject_once", "reject_always"]
        default: return nil
        }
        return wanted.lazy.compactMap { k in permission.options.first { $0.kind == k } }.first
    }
}

/// What one Esc press does, outermost layer last.
public enum EscapeLayer: Equatable, Sendable {
    case closeSearch, clearAnswer, exitReading, leave

    /// Search first, then the answer pin, then reading mode, then the fight. Typed text is never cleared.
    public static func next(searchOpen: Bool, answerPinned: Bool, reading: Bool) -> EscapeLayer {
        if searchOpen { return .closeSearch }
        if answerPinned { return .clearAnswer }
        if reading { return .exitReading }
        return .leave
    }
}
