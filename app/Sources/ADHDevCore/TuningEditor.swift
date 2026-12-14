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
        /// Generated lines show at this strength; the last cycle's lines at full strength.
        public static let generatedAlpha = 0.35
        /// A note's width, the gap a taller note leaves before the next, and how long a left note stays after the pointer.
        public static let noteWidth = 250.0
        public static let noteGap = 8.0
        public static let linger = 0.3
        /// The trigger dot's diameter in the gutter.
        public static let dot = 5.0
        /// The pause after the last edit before `wish/fileState` is asked again.
        public static let stateDelay = 0.3
    }
}
