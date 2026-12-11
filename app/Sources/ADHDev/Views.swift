import AppKit
import ADHDevCore
import SwiftUI

struct LevelUpBanner: View {
    @Environment(BoardStore.self) private var store
    @State private var shown = false

    var body: some View {
        ZStack {
            if shown {
                Skin.card.opacity(0.6).ignoresSafeArea().transition(.opacity)
                Text((Skin.wording.level).uppercased() + " \(store.board?.stats.level ?? 1)").font(Skin.mono(64, .black))
                    .foregroundStyle(LinearGradient(colors: [Skin.blue, Skin.purple, Skin.red], startPoint: .leading, endPoint: .trailing))
                    .glow(Skin.purple, 30)
                    .transition(.scale(scale: 1.4).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .task(id: store.levelUps) {
            guard store.levelUps > 0, Prefs.bool(Prefs.Key.levelBanner) else { return }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.5)) { shown = true }
            try? await Task.sleep(for: .seconds(Tuning.Feedback.levelUpBanner))
            withAnimation(.easeOut(duration: 0.3)) { shown = false }
        }
    }
}
