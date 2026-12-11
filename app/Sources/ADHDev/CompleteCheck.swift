import ADHDevCore
import SwiftUI

private typealias T = Tuning.Check

/// The one-click check that completes a list row. It acts on mouse-down; the check stroke, pop and sparks play on
/// the result, so ticking off several rows in a row never waits on the juice. `onComplete` returning false (the
/// daemon refused) un-checks it; the undo toast covers a wrong click.
struct CompleteCheck: View {
    @Environment(\.skin) private var skin
    let color: Color
    let onComplete: () async -> Bool

    @State private var hover = false
    @State private var done = false
    @State private var stroke: CGFloat = 0
    @State private var burst = false
    @State private var pop = false

    var body: some View {
        ZStack {
            ForEach(0..<10, id: \.self) { i in
                let a = Double(i) / 10 * 2 * .pi
                Circle().fill(color).frame(width: 4, height: 4)
                    .offset(x: burst ? cos(a) * T.sparkDistance : 0, y: burst ? sin(a) * T.sparkDistance : 0)
                    .opacity(burst ? 0 : (done ? 1 : 0))
            }
            Circle()
                .fill(color.opacity(done ? 0.9 : hover ? 0.18 : 0.06))
                .overlay(Circle().stroke(color.opacity(hover || done ? 0.9 : 0.45), lineWidth: 1.5))
                .glow(color.opacity(done ? 1 : hover ? 0.6 : 0), done ? 12 : 6)
            CheckMark().trim(from: 0, to: done ? stroke : (hover ? 1 : 0))
                .stroke(done ? skin.ink.shade : color.opacity(0.5), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .frame(width: 11, height: 9)
        }
        .frame(width: T.size, height: T.size)
        .scaleEffect(pop ? T.pop : hover ? T.hoverScale : 1)
        .animation(.spring(response: 0.18, dampingFraction: 0.45), value: pop)
        .animation(.spring(response: 0.2, dampingFraction: 0.6), value: hover)
        .contentShape(Circle().inset(by: -8))
        .onHover { h in hover = h; if h { Sound.hover(); Haptics.align() } }
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !done { check() } })
        .accessibilityElement()
        .accessibilityLabel("Complete")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if !done { check() } }
        .frame(width: T.slot)
    }

    private func check() {
        done = true; stroke = 0; pop = true
        Haptics.level()
        withAnimation(.easeOut(duration: T.stroke)) { stroke = 1 }
        withAnimation(.easeOut(duration: T.burst)) { burst = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Tuning.Juice.afterglowPop))
            pop = false
        }
        Task { @MainActor in
            if await onComplete() { return }
            done = false; burst = false; stroke = 0
        }
    }
}

private struct CheckMark: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}
