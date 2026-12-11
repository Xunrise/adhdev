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
