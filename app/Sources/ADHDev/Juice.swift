import AppKit
import ADHDevCore
import SwiftUI

private typealias J = Tuning.Juice

/// Hover predicts: lift, glow, a tick and the pointing hand. Use it directly on elements that own their press
/// (rows with their own controls); everything clickable goes through `JuicyButton`.
extension View {
    func juicyHover(_ color: Color? = nil, lift: Double? = nil) -> some View {
        modifier(JuicyHover(color: color, lift: lift))
    }
}

private struct JuicyHover: ViewModifier {
    @Environment(\.skin) private var skin
    let color: Color?
    let lift: Double?
    @AppStorage(Prefs.Key.hoverLift) private var lifts = true
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .brightness(hover ? 0.05 : 0)
            .glow((color ?? skin.ink.primary).opacity(hover ? 0.6 : 0), hover ? 18 : 0)
            .scaleEffect(hover && lifts ? lift ?? skin.motion.hoverLift : 1)
            .animation(.spring(response: skin.motion.hoverResponse, dampingFraction: skin.motion.hoverDamping), value: hover)
            .onHover { h in
                hover = h
                if h { Sound.hover(); Haptics.align(); NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
    }
}

/// The app's button. Hover predicts, press anticipates (squish, thunk, the element charges up), release acts:
/// `action` runs at once, then the element pops and a shockwave and sparks burst out with a chime. Juice never
/// delays the action. With `fireOnPress` the action runs on mouse-down instead (the sidebar, like native macOS
/// sidebars) and the afterglow plays from there. Released outside the element: ripple and blip only.
///
/// Built on `Button` (press state from `isPressed`, pointer position from `onContinuousHover`), so there is no
/// per-element drag gesture or GeometryReader; the burst mounts its own GeometryReader only while it plays.
struct JuicyButton<Label: View>: View {
    @Environment(\.skin) private var skin
    var color: Color?
    var lift: Double?
    var radius: CGFloat = 12
    var fireOnPress = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @AppStorage(Prefs.Key.hoverLift) private var lifts = true
    @AppStorage(Prefs.Key.sparks) private var sparks = true
    @State private var hover = false
    @State private var pressed = false
    @State private var pop = false
    @State private var charge: CGFloat = 0
    @State private var flash = 0.0
    @State private var white = 0.0
    @State private var ripple = false
    @State private var rippling = false  // the ripple circle exists only while it plays
    @State private var burst: CGFloat = 0
    @State private var bursting = false
    @State private var released = false  // the button's action ran for this press
    @State private var pointer = Pointer()

    private var hoverScale: Double { lifts ? lift ?? skin.motion.hoverLift : 1 }
    private var tint: Color { color ?? skin.ink.primary }
    private var corner: CGFloat { skin.r(radius) }

    /// The last pointer position, kept out of view state so moving the mouse never invalidates the view.
    private final class Pointer { var location = CGPoint.zero }

    var body: some View {
        Button(action: release, label: label)
            .buttonStyle(PressReader(pressed: $pressed))
            .overlay {
                ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [tint.opacity(0.1), tint.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
                        .scaleEffect(x: charge, anchor: .leading)
                    RoundedRectangle(cornerRadius: corner).fill(tint.opacity(flash))
                    RoundedRectangle(cornerRadius: corner).fill(skin.ink.ink.opacity(white))
                    if rippling {
                        Circle().fill(tint.opacity(ripple ? 0 : 0.45))
                            .frame(width: 30, height: 30)
                            .scaleEffect(ripple ? 9 : 0.2)
                            .position(pointer.location)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: corner))
                .allowsHitTesting(false)
            }
            .overlay {
                if bursting && sparks && skin.motion.sparks > 0 { ReliefBurst(t: burst, color: tint, radius: corner).allowsHitTesting(false) }
            }
            .brightness(hover ? 0.05 : 0)
            .glow(tint.opacity(hover || bursting ? 0.6 : 0), hover || bursting ? 18 : 0)
            .scaleEffect(pop ? hoverScale + skin.motion.popLift : pressed ? skin.motion.pressScale : hover ? hoverScale : 1)
            .animation(.spring(response: skin.motion.hoverResponse, dampingFraction: skin.motion.hoverDamping), value: hover)
            .animation(.spring(response: J.pressResponse, dampingFraction: skin.motion.pressDamping), value: pressed)
            .animation(.spring(response: J.popResponse, dampingFraction: skin.motion.popDamping), value: pop)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    pointer.location = p
                    if !hover { hover = true; Sound.hover(); Haptics.align(); NSCursor.pointingHand.push() }
                case .ended:
                    hover = false; NSCursor.pop()
                }
            }
            .onChange(of: pressed) { _, down in down ? pressDown() : pressUp() }
    }

    private func pressDown() {
        Sound.press(); Haptics.tap()
        if fireOnPress { action(); afterglow(); return }
        ripple = false
        withAnimation(.easeOut(duration: J.chargeHoldDuration)) { charge = J.chargeHold }
    }

    private func pressUp() {
        if fireOnPress { released = false; return }  // already acted on press; no cancel feedback
        // The button's action and isPressed settle in either order; look after both have.
        Task { @MainActor in
            await Task.yield()
            if released { released = false; return }
            withAnimation(.easeOut(duration: 0.2)) { charge = 0 }
            Sound.click(); Haptics.align()
            flash = 0.3
            ripple = false; rippling = true
            withAnimation(.easeOut(duration: J.rippleDuration)) { ripple = true; flash = 0 } completion: { rippling = false }
        }
    }

    /// Acts first, then the afterglow plays on the result.
    private func release() {
        released = true
        guard !fireOnPress else { return }
        action()
        Haptics.thud()
        afterglow()
    }

    private func afterglow() {
        Sound.relief()
        bursting = true; burst = 0; white = 0.35; pop = true
        withAnimation(.easeOut(duration: J.afterglow)) { burst = 1; white = 0; charge = 0 } completion: { bursting = false }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(J.afterglowPop))
            pop = false
        }
    }
}

private struct PressReader: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, p in pressed = p }
    }
}

/// Shockwave ring and sparks expanding past the element's edges; t runs 0 -> 1.
private struct ReliefBurst: View {
    @Environment(\.skin) private var skin
    let t: CGFloat
    let color: Color
    let radius: CGFloat

    var body: some View {
        GeometryReader { g in
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let n = skin.motion.sparks
            ZStack {
                RoundedRectangle(cornerRadius: radius + 18 * t)
                    .stroke(color, lineWidth: 3 * (1 - t) + 0.5)
                    .padding(-22 * t)
                    .opacity(Double(1 - t))
                    .glow(color, 10)
                ForEach(0..<n, id: \.self) { i in
                    let a = Double(i) / Double(n) * 2 * .pi + 0.2
                    let r = 0.5 * max(g.size.width, g.size.height) * (0.45 + 0.75 * t)
                    Circle().fill(i % 3 == 0 ? skin.ink.ink : color)
                        .frame(width: 5 * (1 - t) + 1, height: 5 * (1 - t) + 1)
                        .glow(color, 4)
                        .position(x: c.x + cos(a) * r, y: c.y + sin(a) * r * 0.6)
                        .opacity(Double(1 - t))
                }
            }
        }
    }
}
