import AppKit
import ADHDevCore

/// Force Touch trackpad feedback. macOS offers three patterns; a double tap reads as a heavier thud.
/// Every pattern goes through `perform`, which honours the haptics setting.
enum Haptics {
    private static func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard Prefs.bool(Prefs.Key.haptics) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
    static func tap() { perform(.generic) }
    static func align() { perform(.alignment) }
    static func level() { perform(.levelChange) }
    static func thud() {
        // Cozy never thuds: the press releases with a soft alignment click.
        if Prefs.skin() == .cozy { return align() }
        perform(.levelChange)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            perform(.levelChange)
        }
    }
}
