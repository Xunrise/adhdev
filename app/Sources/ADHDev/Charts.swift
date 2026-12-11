import Charts
import ADHDevCore
import SwiftUI

private typealias T = Tuning.Juice

/// Charts: hover scrubs with a crosshair, a callout and a tick pitched by the value (`Sound.scrub`). Every chart
/// takes precomputed series from `ChartAggregates`; nothing here aggregates.

struct Callout: View {
    @Environment(\.skin) private var skin
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(skin.font(.label, 10, .bold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(skin.ink.shade.opacity(0.85)).overlay(Capsule().stroke(color.opacity(0.6))))
    }
}

/// Transparent layer over a chart's plot area reporting the pointer in plot coordinates (nil when it leaves),
/// and optionally press and release.
private struct ChartPointer: View {
    let proxy: ChartProxy
    let onMove: (CGPoint?) -> Void
    var onPress: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Void)?
    @State private var down = false

    var body: some View {
        GeometryReader { g in
            let o = proxy.plotFrame.map { g[$0].origin } ?? .zero
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase { onMove(CGPoint(x: p.x - o.x, y: p.y - o.y)) } else { onMove(nil) }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in if !down { down = true; onPress?(CGPoint(x: v.location.x - o.x, y: v.location.y - o.y)) } }
                    .onEnded { v in down = false; onRelease?(CGPoint(x: v.location.x - o.x, y: v.location.y - o.y)) })
        }
    }
}

private func axis(_ skin: Skin) -> some AxisContent {
    AxisMarks { AxisGridLine().foregroundStyle(skin.ink.ink.opacity(0.06)); AxisValueLabel().font(skin.font(.label, 9)) }
}

/// XP by hour of one day (bars) against the mean of the 14 days before (dashed line).
struct HourChart: View {
    @Environment(\.skin) private var skin
    let series: ChartAggregates.HourSeries
    /// The current hour, drawn as a rule, only when the chart shows today.
    var nowHour: Int?
    @State private var sel: Int?

    var body: some View {
        let top = max(1, series.hours.max() ?? 1)
        Chart {
            ForEach(0..<24, id: \.self) { h in
                BarMark(x: .value("Hour", h), y: .value("XP", series.hours[h]), width: .ratio(0.7))
                    .foregroundStyle(LinearGradient(colors: [skin.ink.primary, skin.ink.primary.opacity(0.3)], startPoint: .top, endPoint: .bottom))
                    .opacity(sel == nil || sel == h ? 1 : 0.35).cornerRadius(3)
                LineMark(x: .value("Hour", h), y: .value("Avg", series.average[h]), series: .value("Series", "avg"))
                    .foregroundStyle(skin.ink.xp).interpolationMethod(.catmullRom).lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
            }
            if let nowHour { RuleMark(x: .value("Now", nowHour)).foregroundStyle(skin.ink.ink.opacity(0.25)) }
            if let s = sel {
                RuleMark(x: .value("Sel", s)).foregroundStyle(skin.ink.primary.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Callout(text: "\(s):00 · \(skin.wording.xpAmount(Int(series.hours[s]))) · avg \(String(format: "%.1f", series.average[s]))", color: skin.ink.primary)
                    }
            }
        }
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis { AxisMarks(values: .stride(by: 3)) { AxisValueLabel().font(skin.font(.label, 9)) } }
        .chartYAxis { axis(skin) }
        .chartOverlay { proxy in
            ChartPointer(proxy: proxy) { p in
                sel = p.flatMap { proxy.value(atX: $0.x, as: Double.self) }.map { Int($0.rounded()) }.flatMap { (0..<24).contains($0) ? $0 : nil }
            }
        }
        .onChange(of: sel) { _, v in if let v { Sound.scrub(series.hours[v] / top); Haptics.align() } }
        .frame(height: 170)
    }
}

/// One value per day as bars or an area; shared by the focus and XP trend charts.
struct DayChart: View {
    @Environment(\.skin) private var skin
    let series: [ChartAggregates.DayValue]
    let color: Color
    let unit: String
    let area: Bool
    @State private var sel: Int?

    var body: some View {
        let top = max(1, series.map(\.value).max() ?? 1)
        Chart {
            ForEach(Array(series.enumerated()), id: \.offset) { i, d in
                if area {
                    AreaMark(x: .value("Day", i), y: .value(unit, d.value))
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Day", i), y: .value(unit, d.value))
                        .foregroundStyle(LinearGradient(colors: [skin.ink.primary, skin.ink.xp, skin.ink.hp], startPoint: .leading, endPoint: .trailing))
                        .lineStyle(StrokeStyle(lineWidth: 2.5)).interpolationMethod(.catmullRom)
                } else {
                    BarMark(x: .value("Day", i), y: .value(unit, d.value), width: .ratio(0.7))
                        .foregroundStyle(LinearGradient(colors: [color, color.opacity(0.25)], startPoint: .top, endPoint: .bottom))
                        .opacity(sel == nil || sel == i ? 1 : 0.35).cornerRadius(3)
                }
            }
            if let s = sel {
                RuleMark(x: .value("Sel", s)).foregroundStyle(color.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Callout(text: "\(series[s].day.suffix(5)) · \(Int(series[s].value)) \(unit)", color: color)
                    }
                if area { PointMark(x: .value("Day", s), y: .value(unit, series[s].value)).symbolSize(90).foregroundStyle(skin.ink.ink) }
            }
        }
        .chartXScale(domain: -0.5...(Double(series.count) - 0.5))
        .chartXAxis {
            AxisMarks(values: Array(stride(from: 0, to: series.count, by: series.count > 14 ? 7 : 2))) { v in
                AxisValueLabel { if let i = v.as(Int.self), series.indices.contains(i) { Text(series[i].day.suffix(5)).font(skin.font(.label, 9)) } }
            }
        }
        .chartYAxis { axis(skin) }
        .chartOverlay { proxy in
            ChartPointer(proxy: proxy) { p in
                sel = p.flatMap { proxy.value(atX: $0.x, as: Double.self) }.map { Int($0.rounded()) }.flatMap { series.indices.contains($0) ? $0 : nil }
            }
        }
        .onChange(of: sel) { _, v in if let v { Sound.scrub(series[v].value / top); Haptics.align() } }
        .frame(height: 170)
    }
}

/// Stacked overdue / open / waiting bar per client. Hover outlines the client's bar in its colour; a press
/// glow-fills it (`Tuning.Juice.barFill`); release on the same bar finishes the fill, then relief, and the list
/// opens `barNavigationDelay` later. Released elsewhere, the fill drains.
struct ClientChart: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    let bars: [ChartAggregates.ClientBar]
    let open: (String) -> Void
    @State private var sel: String?
    @State private var hit: String?
    @State private var fill: CGFloat = 0
    @State private var relief: CGFloat = 0
    @State private var reliefOn = false
    @State private var releasing = false
    @State private var filling: Task<Void, Never>?

    private struct Part: Identifiable { let account: String; let status: String; let n: Int; var id: String { account + status } }

    var body: some View {
        // The chart's categories are the titles the user reads; `named` maps one back to its account.
        let named = Dictionary(bars.map { (store.title(account: $0.account), $0.account) }, uniquingKeysWith: { a, _ in a })
        let parts = bars.flatMap { b -> [Part] in
            let t = store.title(account: b.account)
            return [Part(account: t, status: "Overdue", n: b.overdue), Part(account: t, status: "Open", n: b.open), Part(account: t, status: "Waiting", n: b.waiting)]
        }
        let totals = Dictionary(bars.map { (store.title(account: $0.account), $0.total) }, uniquingKeysWith: { a, _ in a })
        Chart(parts) {
            BarMark(x: .value("Items", $0.n), y: .value("Client", $0.account), height: 14)
                .foregroundStyle(by: .value("Status", $0.status)).cornerRadius(3)
                .opacity(sel == nil || sel == $0.account ? 1 : 0.3)
        }
        .chartForegroundStyleScale(["Overdue": skin.ink.danger, "Open": skin.ink.primary, "Waiting": skin.ink.warn])
        .chartLegend(position: .top, alignment: .leading)
        .chartYAxis { AxisMarks(preset: .extended, position: .leading) { AxisValueLabel(horizontalSpacing: 8).font(skin.font(.label, 10, .semibold)) } }
        .chartXAxis { axis(skin) }
        .chartOverlay { proxy in
            ZStack {
                GeometryReader { g in
                    let o = proxy.plotFrame.map { g[$0].origin } ?? .zero
                    if let a = hit ?? sel, let y = proxy.position(forY: a), let w = proxy.position(forX: totals[a] ?? 0) {
                        highlight(color: skin.account(store.hex(account: named[a] ?? a)), width: max(w, 4) + 8, origin: CGPoint(x: o.x - 4, y: o.y + y), filling: hit == a)
                    }
                }
                .allowsHitTesting(false)
                // Only the outline springs; animating the whole chart makes the axis labels wobble on every hover step.
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: sel)
                ChartPointer(proxy: proxy, onMove: { p in sel = p.flatMap { proxy.value(atY: $0.y, as: String.self) } },
                             onPress: { p in if let a: String = proxy.value(atY: p.y) { press(a) } },
                             onRelease: { p in release(proxy.value(atY: p.y), named: named) })
            }
        }
        .onChange(of: sel) { _, v in if v != nil { Sound.hover(0.5); Haptics.align() } }
        .frame(height: 170)
    }

    /// The hover outline, and while a click plays: the fill, then the shockwave and sparks.
    @ViewBuilder private func highlight(color c: Color, width: CGFloat, origin o: CGPoint, filling: Bool) -> some View {
        RoundedRectangle(cornerRadius: skin.r(5)).stroke(c, lineWidth: 1.5)
            .glow(c, 6).glow(c, 14)
            .frame(width: width, height: 22).offset(x: o.x, y: o.y - 11)
        if filling {
            RoundedRectangle(cornerRadius: skin.r(5))
                .fill(LinearGradient(colors: [c, skin.ink.ink], startPoint: .leading, endPoint: .trailing))
                .overlay(RoundedRectangle(cornerRadius: skin.r(5)).fill(skin.ink.ink.opacity(reliefOn ? 0.8 * Double(1 - relief) : 0)))
                .glow(c, 10).glow(c, 22)
                .frame(width: width * fill, height: 22)
                .scaleEffect(y: reliefOn ? 1 + 0.35 * (1 - relief) : 1)
                .offset(x: o.x, y: o.y - 11)
                .opacity(reliefOn ? Double(1 - relief * 0.6) : 1)
            if reliefOn {
                RoundedRectangle(cornerRadius: skin.r(5) + 10 * relief).stroke(c, lineWidth: 3 * (1 - relief) + 0.5).glow(c, 8)
                    .frame(width: width + 28 * relief, height: 22 + 28 * relief)
                    .offset(x: o.x - 14 * relief, y: o.y - 11 - 14 * relief).opacity(Double(1 - relief))
                ForEach(0..<12, id: \.self) { i in
                    let ang = (Double(i) / 11 - 0.5) * 2.6
                    let r = 8 + 60 * relief
                    Circle().fill(i % 3 == 0 ? skin.ink.ink : c)
                        .frame(width: 5 * (1 - relief) + 1, height: 5 * (1 - relief) + 1).glow(c, 4)
                        .position(x: o.x + width + cos(ang) * r, y: o.y + sin(ang) * r).opacity(Double(1 - relief))
                }
            }
        }
    }

    /// Press: the bar fills in ticks while held, like a progress bar. Release on the same bar finishes the fill,
    /// bursts and opens the list; released elsewhere, the fill drains away.
    private func press(_ title: String) {
        guard hit == nil else { return }
        hit = title; fill = 0; relief = 0; reliefOn = false; releasing = false
        Sound.press(); Haptics.tap()
        let steps = T.barFillSteps, step = T.barFill / Double(steps)
        filling = Task { @MainActor in
            for i in 1...steps {
                try? await Task.sleep(for: .seconds(step))
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: step)) { fill = CGFloat(i) / CGFloat(steps) }
                Haptics.align(); Sound.tick(.detent, Double(i) / Double(steps))
            }
        }
    }

    /// `named` maps a bar's title back to its account.
    private func release(_ at: String?, named: [String: String]) {
        guard let title = hit, !releasing else { return }
        filling?.cancel()
        guard at == title else {
            Haptics.align()
            withAnimation(.easeOut(duration: T.barDrain)) { fill = 0 } completion: { hit = nil }
            return
        }
        releasing = true
        let account = named[title] ?? title
        withAnimation(.easeOut(duration: T.chargeCompletion)) { fill = 1 }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(T.chargeCompletion))
            Sound.relief(); Haptics.thud()
            reliefOn = true
            withAnimation(.easeOut(duration: T.burstDuration)) { relief = 1 }
            try? await Task.sleep(for: .seconds(T.barNavigationDelay))
            open(account)
            try? await Task.sleep(for: .seconds(T.burstDuration))
            hit = nil; reliefOn = false
        }
    }
}
