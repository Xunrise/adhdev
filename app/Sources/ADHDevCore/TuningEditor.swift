import Foundation

extension Tuning {
    /// The editor's gutter marks and minimap, pinned by `EditorTuningTests`.
    public enum Editor {
        /// Width of a change bar in the gutter, and the gap between it and the editor.
        public static let changeBarWidth = 3.0
        /// The minimap scrollbar's width, and the card heights from which it shows an item's name and its doc line.
        public static let minimapWidth = 176.0
        public static let minimapNameHeight = 11.0
        public static let minimapDocHeight = 26.0
        /// A change tick on the minimap's right edge, and the pause after the last edit before the daemon is asked again.
        public static let minimapTickWidth = 4.0
        public static let linesDelay = 0.4
    }
}

extension Tuning {
    /// wishlang-style writing: the gutter marks, the notes in the margin and their hover.
    public enum Wish {
        /// The stripe's left edge and width in the gutter, and how much of its colour shows: generated, the last cycle's,
        /// prototype (amber).
        public static let stripeX = 18.0
        public static let stripeW = 2.0
        public static let generatedAlpha = 0.3
        public static let freshAlpha = 0.9
        public static let prototypeAlpha = 0.5
        /// The trigger dot: diameter and left edge.
        public static let dot = 5.0
        public static let dotX = 16.5
        /// Where the pointer counts as on a line's mark: from x to x, and from the stripe's edge when the line has an eye.
        public static let hitFrom = 15.0
        public static let hitTo = 24.0
        /// How much of the blue shows in `✦ Name`, the names the next cycle will generate, and the gap to the right edge.
        public static let pendingAlpha = 0.8
        public static let pendingTrail = 12.0
        /// A note in the margin: the widest its text is, its padding, the gap a taller note leaves before the next, its edge
        /// line (pinned: wider and blue at this strength) and the text size.
        public static let noteWidth = 340.0
        public static let noteInsetH = 16.0
        public static let noteInsetV = 10.0
        public static let noteGap = 8.0
        public static let noteEdge = 1.0
        public static let notePinnedEdge = 2.0
        public static let notePinnedAlpha = 0.6
        public static let noteFontSize = 12.0
        public static let noteLineSpacing = 2.0
        /// How long a note stays after the pointer left its mark.
        public static let linger = 0.3
        /// The header's status text: the widest it gets.
        public static let statusW = 420.0
        /// The pause after the last edit before `wish/fileState` is asked again.
        public static let stateDelay = 0.3
    }
}
