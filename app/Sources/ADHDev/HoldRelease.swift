import ADHDevCore
import SwiftUI

private typealias T = Tuning.Hold

/// Press-hold-release for heavy completions (defeat a boss, close from the task view). Holding charges it in
/// steps that come faster as it fills (`HoldCharge`), each a trackpad tick and a rising tick over a rising grind,
/// while it squeezes and trembles harder. Full arms it: a breakaway clunk and "Release!". Releasing while armed
/// slams, bursts and runs `onComplete` at once; releasing earlier drains it with a "nope". `onComplete` returning
/// false (the daemon refused) drains it back.
struct HoldRelease: View {
    @Environment(\.skin) private var skin
    let color: Color
    /// Shown once it fired, e.g. the skin's word for defeat.
    var doneLabel = "Done"
    let onComplete: () async -> Bool

    @State private var charge = 0.0
    @State private var holding = false
    @State private var armed = false
    @State private var fired = false
    @State private var jitter = CGSize.zero
    @State private var burst = false
    @State private var shake = 0.0
    @State private var loop: Task<Void, Never>?
    private let physics = HoldCharge()

    private var label: String { fired ? doneLabel : armed ? "Release!" : holding ? "Charging…" : "Hold" }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(color.opacity(0.08)).overlay(Capsule().stroke(color.opacity(0.3 + 0.6 * charge), lineWidth: 1.5))
            Capsule()
                .fill(LinearGradient(colors: [color.opacity(0.3), armed ? skin.ink.ink : color], startPoint: .leading, endPoint: .trailing))
                .frame(width: max(0, T.width * charge))
                .glow(color.opacity(charge), 4 + 18 * charge)
            Text(label).font(skin.font(.label, 10, .heavy)).textCase(skin.caps)
                .foregroundColor(armed ? skin.ink.shade : skin.ink.ink)
                .frame(maxWidth: .infinity)
            ForEach(0..<14, id: \.self) { i in
                let a = Double(i) / 14 * 2 * .pi
                Circle().fill(i % 3 == 0 ? skin.ink.ink : color).frame(width: 5, height: 5).glow(color, 4)
                    .offset(x: T.width / 2 + (burst ? cos(a) * 110 : 0), y: burst ? sin(a) * 40 : 0)
                    .opacity(burst ? 0 : (fired ? 1 : 0))
            }
        }
        .frame(width: T.width, height: T.height)
        .scaleEffect(fired ? T.pop : holding ? 1 - T.squeeze * charge : 1)
        .offset(x: jitter.width + shake, y: jitter.height)
        .animation(.spring(response: 0.2, dampingFraction: 0.4), value: fired)
        .contentShape(Capsule())
        .juicyHover(color, lift: 1.02)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !holding && !fired { begin() } }
            .onEnded { _ in end() })
        .accessibilityElement()
        .accessibilityLabel(doneLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if !fired { fire() } }
        .onDisappear { loop?.cancel(); Sound.drag(nil) }
    }

    private func begin() {
        holding = true
        Sound.grab(); Haptics.tap()
        loop = Task { @MainActor in
            var p = 0.0
            while !physics.isArmed(progress: p) {
                let step = physics.step(progress: p)
                try? await Task.sleep(for: .seconds(step))
                if Task.isCancelled { return }
                p = physics.advance(progress: p)
                withAnimation(.linear(duration: step)) { charge = p }
                jitter = tremble(T.tremble * p)
                Haptics.align(); Sound.tick(.detent, p); Sound.drag(p)
            }
            armed = true
            Sound.breakaway(); Haptics.level()
            while !Task.isCancelled {
                jitter = tremble(T.tremble)
                try? await Task.sleep(for: .seconds(T.trembleInterval))
            }
        }
    }

    private func tremble(_ amount: Double) -> CGSize {
        CGSize(width: .random(in: -1...1) * amount, height: .random(in: -1...1) * amount * 0.6)
    }

    private func end() {
        guard holding else { return }
        loop?.cancel(); loop = nil
        holding = false; jitter = .zero
        Sound.drag(nil)
        if armed { fire() } else { drain(nope: physics.nopes(progress: charge)) }
    }

    private func fire() {
        armed = false; fired = true; charge = 1
        Sound.slam(); Haptics.thud()
        withAnimation(.easeOut(duration: T.burst)) { burst = true }
        withAnimation(.spring(response: 0.08, dampingFraction: 0.2)) { shake = 8 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            withAnimation(.spring(response: 0.25, dampingFraction: 0.3)) { shake = 0 }
        }
        Task { @MainActor in
            if await onComplete() { return }
            fired = false; burst = false
            drain(nope: false)
        }
    }

    private func drain(nope: Bool) {
        if nope { Sound.release(charge) }
        withAnimation(.spring(response: T.drainResponse, dampingFraction: T.drainDamping)) { charge = 0 }
    }
}
