import Charts
import DashCore
import SwiftUI

private extension FocusTimer.Tone {
    var color: Color { self == .rest ? Neon.rest : self == .warning ? .orange : .green }
}

// MARK: - Ring

/// The glowing ring: a trimmed arc with a spark on its head. `t` drives the glow pulse and the last-ten-seconds beat.
private struct RingArt<Center: View>: View {
    let frac: Double
    let color: Color
    let size: CGFloat
    let t: Double
    var beat = false
    var spark = true
    @ViewBuilder let center: Center

    var body: some View {
        let pulse = beat ? 1 + 0.05 * abs(sin(t * .pi)) : 1
        ZStack {
            Circle().stroke(color.opacity(0.12), lineWidth: size * 0.06)
            Circle().trim(from: 0, to: frac)
                .stroke(AngularGradient(colors: [color.opacity(0.4), color, .white], center: .center, startAngle: .degrees(0), endAngle: .degrees(360 * max(0.01, frac))),
                        style: StrokeStyle(lineWidth: size * 0.06, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color, radius: 8 + 6 * (0.5 + 0.5 * sin(t * 2)))
            if spark {
                let a = Angle.degrees(360 * frac - 90).radians
                Circle().fill(.white).frame(width: size * 0.05, height: size * 0.05)
                    .shadow(color: color, radius: 10).shadow(color: .white, radius: 4)
                    .offset(x: cos(a) * size / 2, y: sin(a) * size / 2)
            }
            center
        }
        .scaleEffect(pulse)
        .frame(width: size, height: size)
    }
}

/// A running block. The only widget view that reads `Clock`, so the 1 s tick redraws just this. The per-frame
/// `TimelineView` runs only while the ring is on screen and the window is active.
private struct RunningRing: View {
    @Environment(Clock.self) private var clock
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    let block: ActiveBlock
    let size: CGFloat
    var title: String?

    var body: some View {
        let rem = FocusTimer.remaining(block, now: clock.now)
        let color = FocusTimer.tone(isBreak: block.isBreak, remaining: rem).color
        let frac = FocusTimer.fraction(block, now: clock.now)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !visible || phase != .active)) { tl in
            RingArt(frac: frac, color: color, size: size, t: tl.date.timeIntervalSinceReferenceDate, beat: FocusTimer.tickSecond(rem) != nil) {
                VStack(spacing: 2) {
                    Text(block.isBreak ? "BREAK" : "FOCUS").font(.system(size: size * 0.06, weight: .heavy, design: .monospaced)).foregroundColor(color)
                    Text(Formatting.mmss(rem)).font(.system(size: size * 0.2, weight: .black, design: .monospaced))
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: Int(rem))
                    if let title { Text(title).font(.system(size: size * 0.045)).lineLimit(1).opacity(0.6).frame(maxWidth: size * 0.7) }
                }
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .onChange(of: Int(rem)) { _, _ in
            if Prefs.bool(Prefs.Key.countdown), let s = FocusTimer.tickSecond(rem) { Sound.tick(.countdown, Double(Tuning.Feedback.tickLastSeconds - s) / Double(Tuning.Feedback.tickLastSeconds)); Haptics.align() }
        }
    }
}

/// No block: the length the next one starts with, or the break on offer. Static, reads no clock.
private struct IdleRing: View {
    let minutes: Int
    let offer: Int?
    let size: CGFloat

    var body: some View {
        let color: Color = offer != nil ? Neon.rest : .green
        RingArt(frac: 1, color: color.opacity(0.5), size: size, t: 0, spark: false) {
            VStack(spacing: 2) {
                Text(offer != nil ? "WELL DONE" : "READY").font(.system(size: size * 0.06, weight: .heavy, design: .monospaced)).foregroundColor(color)
                Text(Formatting.mmss(Double((offer ?? minutes) * 60))).font(.system(size: size * 0.2, weight: .black, design: .monospaced))
            }
        }
    }
}

// MARK: - Widget

/// The pomodoro: ring, presets and +/-5 before starting, -5/+5/Done/Abandon while running, the break on offer
/// after a completed block. Reads `BoardStore.focus` (changes when a block starts or ends), never the clock.
struct FocusWidget: View {
    @Environment(BoardStore.self) private var store
    @AppStorage(Prefs.Key.presets) private var presets = Prefs.defaultPresets
    var size: CGFloat = 220

    var body: some View {
        let active = store.focus?.active
        VStack(spacing: 14) {
            if let a = active {
                RunningRing(block: a, size: size, title: a.ref.flatMap { store.entries[$0]?.item.title })
            } else {
                IdleRing(minutes: store.focusLength, offer: store.breakOffer, size: size)
            }
            controls(active)
        }
    }

    @ViewBuilder private func controls(_ active: ActiveBlock?) -> some View {
        if active != nil {
            HStack(spacing: 6) {
                Chip(label: "−5", on: false, color: .green) { Task { await store.adjustFocus(by: -Tuning.Focus.step) } }
                Chip(label: "+5", on: false, color: .green) { Task { await store.adjustFocus(by: Tuning.Focus.step) } }
                Chip(label: "✓ DONE", on: false, color: .cyan) { Task { await store.stopFocus(completed: true) } }
                Chip(label: "ABANDON", on: false, color: Neon.red) { Task { await store.stopFocus(completed: false) } }
            }
        } else if let b = store.breakOffer {
            HStack(spacing: 8) {
                NavButton(label: "☕ \(b)-MIN BREAK") { Task { await store.startBreak(b) } }
                NavButton(label: "SKIP") { store.skipBreak(); Sound.click() }
            }
        } else {
            HStack(spacing: 6) {
                ForEach(Prefs.presets(presets), id: \.self) { m in
                    Chip(label: "\(m)", on: store.focusLength == m, color: .green) { store.focusLength = m }
                }
                Chip(label: "−", on: false, color: .green) { store.focusLength = FocusTimer.clamp(store.focusLength - Tuning.Focus.step) }
                Chip(label: "+", on: false, color: .green) { store.focusLength = FocusTimer.clamp(store.focusLength + Tuning.Focus.step) }
            }
            NavButton(label: "▶ START FOCUS") { Task { await store.startFocus() } }
        }
    }
}

/// "Start focus on it": a block of the chosen length about this task. Starting over a break replaces the break.
struct StartFocusButton: View {
    @Environment(BoardStore.self) private var store
    let ref: String

    var body: some View {
        let active = store.focus?.active
        if let a = active, !a.isBreak {
            Text(a.ref == ref ? "◉ FOCUSING" : "◉ FOCUS RUNNING").font(.system(size: 11, weight: .heavy, design: .monospaced))
                .foregroundColor(.green).opacity(a.ref == ref ? 1 : 0.4)
        } else {
            NavButton(label: "▶ START FOCUS · \(store.focusLength)M") { Task { await store.startFocus(ref: ref) } }
        }
    }
}

// MARK: - Top-bar dock

/// A small ring in the top bar; click opens the full widget.
struct FocusDock: View {
    @Environment(BoardStore.self) private var store
    @State private var open = false

    var body: some View {
        let active = store.focus?.active
        HStack(spacing: 10) {
            if let a = active, let r = a.ref, let it = store.entries[r]?.item {
                Text(it.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).frame(maxWidth: 220, alignment: .trailing)
            } else if active == nil, store.breakOffer != nil {
                Text("☕ break time").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundColor(Neon.rest)
            }
            JuicyButton(color: .green, lift: 1.08, radius: 26, action: { open = true }) {
                Group {
                    if let a = active { DockRing(block: a) } else { DockIdle(offering: store.breakOffer != nil) }
                }
                .frame(width: 52, height: 52).contentShape(Circle())
            }
            .popover(isPresented: $open) { FocusWidget(size: 200).padding(20).frame(width: 300) }
        }
    }
}

private struct DockRing: View {
    @Environment(Clock.self) private var clock
    let block: ActiveBlock

    var body: some View {
        let rem = FocusTimer.remaining(block, now: clock.now)
        let color = FocusTimer.tone(isBreak: block.isBreak, remaining: rem).color
        ZStack {
            Circle().stroke(.white.opacity(0.1), lineWidth: 4)
            Circle().trim(from: 0, to: FocusTimer.fraction(block, now: clock.now))
                .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90)).shadow(color: color, radius: 6)
            Text(Formatting.mmss(rem)).font(.system(size: 11, weight: .bold, design: .monospaced))
        }
    }
}

private struct DockIdle: View {
    let offering: Bool
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.1), lineWidth: 4)
            Text(offering ? "☕" : "▶").font(.system(size: 13, weight: .bold, design: .monospaced))
        }
    }
}

// MARK: - FOCUS page

struct FocusPage: View {
    @Environment(BoardStore.self) private var store

    var body: some View {
        let s = store.focusStats
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    Panel("POMODORO") { FocusWidget(size: 240).frame(maxWidth: .infinity) }.frame(width: 340)
                    VStack(spacing: 14) {
                        HStack(spacing: 14) {
                            Tile(icon: "timer", title: "TODAY", value: "\(s?.minutesToday ?? 0)m", sub: "\(s?.finishedToday ?? 0) blocks done", color: .green)
                            Tile(icon: "calendar", title: "7 DAYS", value: "\(s?.minutes7 ?? 0)m",
                                 sub: s?.vsPrevWeek.map { String(format: "%+d%% vs week before", $0) } ?? "no week before", color: .cyan)
                            Tile(icon: "flame.fill", title: "FOCUS STREAK", value: Formatting.days(s?.streak ?? 0), sub: "days with a finished block", color: .orange)
                        }
                        HStack(spacing: 14) {
                            Tile(icon: "checkmark.seal.fill", title: "COMPLETION", value: s?.completionRate.map { "\($0)%" } ?? "-",
                                 sub: "\(s?.finished ?? 0) of \(s?.rated ?? 0) blocks finished", color: .purple)
                            Tile(icon: "ruler", title: "AVG BLOCK", value: "\(s?.avgFinished ?? 0)m", sub: "of finished blocks", color: .pink)
                            Tile(icon: "cup.and.saucer.fill", title: "BREAKS", value: "\(s?.breaks ?? 0)", sub: "taken", color: Neon.rest)
                        }
                    }
                }
                if let s {
                    HStack(alignment: .top, spacing: 14) {
                        Panel("FOCUS MINUTES · 30 DAYS") { DayMinutesChart(days: s.dayMinutes) }
                        Panel("WHEN YOU FOCUS · WEEKDAY × HOUR") { Heatmap(grid: s.heatmap) }
                    }
                    HStack(alignment: .top, spacing: 14) {
                        Panel("BY CLIENT · 30 DAYS") { ClientMinutesChart(clients: s.clients) }
                        Panel("SESSIONS") { SessionList(sessions: s.sessions) }
                    }
                } else {
                    Text("No blocks yet.").font(.system(size: 12, design: .monospaced)).opacity(0.5)
                }
            }
            .padding(20)
        }
    }
}

private struct DayMinutesChart: View {
    let days: [FocusStats.DayMinutes]

    var body: some View {
        let from = Formatting.day(days.first?.day ?? "") ?? .now
        let to = Calendar.current.date(byAdding: .day, value: 1, to: Formatting.day(days.last?.day ?? "") ?? .now) ?? .now
        Chart(days) { d in
            let x = Formatting.day(d.day) ?? from
            BarMark(x: .value("Day", x, unit: .day), y: .value("Minutes", d.finished)).foregroundStyle(by: .value("Kind", "finished")).cornerRadius(3)
            BarMark(x: .value("Day", x, unit: .day), y: .value("Minutes", d.abandoned)).foregroundStyle(by: .value("Kind", "abandoned")).cornerRadius(3)
        }
        .chartForegroundStyleScale(["finished": Color.green, "abandoned": Neon.red.opacity(0.6)])
        .chartXScale(domain: from...to)
        .chartLegend(position: .top, alignment: .leading)
        .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) { AxisValueLabel(format: .dateTime.day().month(.abbreviated)).font(.system(size: 9, design: .monospaced)) } }
        .frame(height: 180)
    }
}

private struct Heatmap: View {
    let grid: [[Int]]
    private static let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        let top = Double(max(1, grid.flatMap { $0 }.max() ?? 1))
        let used = grid.flatMap { $0.indices.filter { h in grid.contains { $0[h] > 0 } } }
        let hours = min(6, used.min() ?? 6)...max(22, used.max() ?? 22)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(0..<7, id: \.self) { r in
                HStack(spacing: 3) {
                    Text(Self.names[r]).font(.system(size: 9, design: .monospaced)).opacity(0.5).frame(width: 28, alignment: .leading)
                    ForEach(Array(hours), id: \.self) { h in
                        let m = grid[r][h], k = Double(m) / top
                        RoundedRectangle(cornerRadius: 2).fill(m == 0 ? Color.white.opacity(0.05) : Color.green.opacity(0.25 + 0.75 * k))
                            .frame(width: 16, height: 16).shadow(color: .green.opacity(k > 0.6 ? 0.8 : 0), radius: 4)
                            .help("\(Self.names[r]) \(h):00 · \(m) min")
                    }
                }
            }
            HStack(spacing: 3) {
                Spacer().frame(width: 28)
                ForEach(Array(hours), id: \.self) { h in Text(h % 3 == 0 ? "\(h)" : "").font(.system(size: 8, design: .monospaced)).opacity(0.4).frame(width: 16) }
            }
        }
    }
}

private struct ClientMinutesChart: View {
    @Environment(BoardStore.self) private var store
    let clients: [FocusStats.ClientMinutes]

    var body: some View {
        Chart(clients) { c in
            BarMark(x: .value("Minutes", c.minutes), y: .value("Client", c.name), height: 14)
                .foregroundStyle(store.color(account: c.name)).cornerRadius(3)
                .annotation(position: .trailing) { Text("\(c.minutes)m").font(.system(size: 9, design: .monospaced)).opacity(0.6) }
        }
        .chartYAxis { AxisMarks(preset: .extended, position: .leading) { AxisValueLabel(horizontalSpacing: 8).font(.system(size: 10, weight: .semibold, design: .monospaced)) } }
        .frame(height: max(120, CGFloat(clients.count) * 26))
    }
}

private struct SessionList: View {
    @Environment(BoardStore.self) private var store
    let sessions: [FocusStats.Session]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(sessions.prefix(80)) { s in
                    let (icon, color): (String, Color) = s.isBreak ? ("cup.and.saucer.fill", Neon.rest)
                        : s.outcome == "completed" ? ("checkmark.circle.fill", .green) : ("xmark.circle", Neon.red)
                    HStack(spacing: 10) {
                        Text(s.started.formatted(.dateTime.month(.abbreviated).day().hour().minute())).font(.system(size: 10, design: .monospaced)).opacity(0.5).frame(width: 110, alignment: .leading)
                        Image(systemName: icon).foregroundColor(color)
                        Text(title(s)).font(.system(size: 11)).lineLimit(1)
                        Spacer()
                        Text("\(s.actual)/\(s.planned)m").font(.system(size: 10, weight: .bold, design: .monospaced)).opacity(0.7)
                    }
                    .padding(.vertical, 5).padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.03)))
                }
            }
        }
        .frame(height: 240)
    }

    private func title(_ s: FocusStats.Session) -> String {
        s.isBreak ? "Break" : s.ref.map { store.entries[$0]?.item.title ?? $0 } ?? FocusStats.freeFocus
    }
}
