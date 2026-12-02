import DashCore
import SwiftUI

private typealias T = Tuning.Slider

/// The heavy slide-to-complete control. The maths is `SliderPhysics`; this view wires it to the knob spring,
/// detent ticks and haptics, the grind voice, the breakaway clunk, the lock slam and the early-release "nope".
/// `onComplete` runs `Tuning.Slider.completeDelay` after the lock; returning false (the daemon refused) springs
/// the knob back.
struct CompleteSlider: View {
    @Environment(\.skin) private var skin
    let color: Color
    let onComplete: () async -> Bool

    @State private var x = 0.0
    @State private var dragging = false
    @State private var locked = false
    @State private var detent = 0
    @State private var burst = false
    @State private var shake = 0.0
    @State private var broke = false  // past the static-friction zone
    private let physics = SliderPhysics()
    private var travel: Double { T.travel }
    private var p: Double { x / travel }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(skin.ink.ink.opacity(0.05)).overlay(Capsule().stroke(color.opacity(0.2 + 0.6 * p), lineWidth: 1))
            Capsule()
                .fill(LinearGradient(colors: [color.opacity(0.05), color.opacity(0.25 + 0.6 * p)], startPoint: .leading, endPoint: .trailing))
                .frame(width: x + T.knob + 4)
                .glow(color.opacity(p), 14 * p)
            HStack(spacing: 0) {
                ForEach(1..<T.detents, id: \.self) { i in
                    Spacer()
                    Capsule().fill(skin.ink.ink.opacity(Double(i) / Double(T.detents) <= p ? 0.7 : 0.12)).frame(width: 2, height: 8)
                }
                Spacer()
            }.padding(.horizontal, T.knob / 2 + 2)
            Text(locked ? "Done" : "Slide  ›››").font(skin.font(.label, 9, .heavy)).textCase(skin.caps)
                .opacity(locked ? 1 : max(0, 0.45 - p)).frame(maxWidth: .infinity)
            ZStack {
                ForEach(0..<10, id: \.self) { i in
                    let a = Double(i) / 10 * 2 * .pi
                    Circle().fill(color).frame(width: 4, height: 4)
                        .offset(x: burst ? cos(a) * 34 : 0, y: burst ? sin(a) * 34 : 0)
                        .opacity(burst ? 0 : (locked ? 1 : 0))
                }
                Circle()
                    .fill(RadialGradient(colors: [skin.ink.ink, color.opacity(0.9)], center: .topLeading, startRadius: 2, endRadius: 30))
                    .overlay(Image(systemName: locked ? "checkmark" : "chevron.right").font(skin.font(.body, 12, .black)).foregroundColor(skin.ink.shade.opacity(0.7)))
                    .glow(color.opacity(dragging || locked ? 1 : 0.4), dragging ? 12 : 4)
                    .scaleEffect(locked ? 1.15 : dragging ? 1.1 : 1)
            }
            .frame(width: T.knob, height: T.knob)
            .offset(x: 2 + x)
            .gesture(drag)
        }
        .frame(width: T.width, height: T.knob + 4)
        .offset(x: shake)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard !locked else { return }
                if !dragging { dragging = true; Sound.grab() }
                let raw = max(0, v.translation.width)
                if physics.hasBrokenLoose(raw: raw) && !broke { broke = true; Sound.breakaway(); Haptics.tap() }
                withAnimation(.interactiveSpring(response: T.knobResponse, dampingFraction: T.knobDamping)) { x = physics.target(raw: raw) }
                let d = physics.detent(raw: raw)
                if d != detent {
                    if d > detent { Sound.tick(.detent, Double(d) / Double(T.detents)); Haptics.align() }
                    detent = d
                }
                Sound.drag(physics.progress(raw: raw))
            }
            .onEnded { _ in
                guard !locked else { return }
                dragging = false
                broke = false
                Sound.drag(nil)
                if physics.commits(progress: p) { lock() } else {
                    if physics.nopes(progress: p) { Sound.release(p) }
                    withAnimation(.spring(response: T.returnResponse, dampingFraction: T.returnDamping)) { x = 0 }
                    detent = 0
                }
            }
    }

    private func lock() {
        locked = true
        withAnimation(.spring(response: T.lockResponse, dampingFraction: T.lockDamping)) { x = travel }
        Sound.slam(); Haptics.level()
        withAnimation(.easeOut(duration: 0.6)) { burst = true }
        withAnimation(.spring(response: 0.08, dampingFraction: 0.2)) { shake = 6 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.spring(response: 0.25, dampingFraction: 0.3)) { shake = 0 }
            try? await Task.sleep(for: .seconds(T.completeDelay - 0.06))
            if await onComplete() { return }
            locked = false; burst = false; detent = 0
            withAnimation(.spring(response: T.returnResponse, dampingFraction: T.returnDamping)) { x = 0 }
        }
    }
}
