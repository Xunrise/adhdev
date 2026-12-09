import Foundation

/// The chat header's route: one item per thing you said, a gate where what you said was a workflow gate.
public enum RouteStrip {
    public struct Item: Equatable, Identifiable, Sendable {
        public enum Kind: Equatable, Sendable { case say, gate }
        public let kind: Kind
        /// The turn the item came from; the thread's message for it is `p<turn>`.
        public let turn: Int
        public let at: String
        public let text: String
        public var id: Int { turn }
        public var messageID: String { "p\(turn)" }
    }

    /// What starts a gate: the replies the workflow offers as buttons.
    static let gates = ["Feels right", "Write them", "Approve", "Ship it"]

    /// Oldest first, as the turns are. A briefing counts by what it showed you (a task started from a sentence keeps
    /// that sentence in `shown`); one that showed nothing, and empty prompts, are skipped.
    public static func items(_ turns: [Turn]) -> [Item] {
        turns.compactMap { t in
            let said = t.isSeed ? t.shown?.trimmingCharacters(in: .whitespacesAndNewlines) : Conversation.prompt(of: t)?.plainText
            guard let text = said, !text.isEmpty else { return nil }
            let gate = gates.contains { text.range(of: $0, options: [.anchored, .caseInsensitive]) != nil }
            return Item(kind: gate ? .gate : .say, turn: t.id, at: t.started, text: text)
        }
    }
}
