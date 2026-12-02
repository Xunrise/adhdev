import AppKit

/// Force Touch trackpad feedback. macOS offers three patterns; a double tap reads as a heavier thud.
enum Haptics {
    private static var performer: NSHapticFeedbackPerformer { NSHapticFeedbackManager.defaultPerformer }
    static func tap() { performer.perform(.generic, performanceTime: .now) }
    static func align() { performer.perform(.alignment, performanceTime: .now) }
    static func level() { performer.perform(.levelChange, performanceTime: .now) }
    static func thud() {
        performer.perform(.levelChange, performanceTime: .now)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            performer.perform(.levelChange, performanceTime: .now)
        }
    }
}
