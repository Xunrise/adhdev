import CoreGraphics
import Foundation

/// Where the bosses stand on the fight stage. Pure geometry, shared by drawing and picking, so a boss can never be
/// drawn somewhere it cannot be clicked. Every boss owns a cell; its footprint (and the sway inside the cell) never
/// leaves it, so nothing clips at the stage edge, bosses never overlap, and no boss covers the cozy window.
public enum StageLayout {
    public enum Mode: Equatable, Sendable {
        /// Bosses side by side below the window.
        case row
        /// Reading mode: bosses stacked vertically, centred.
        case strip
    }

    public struct Slot: Equatable, Sendable {
        public let index: Int
        /// Resting centre.
        public let center: CGPoint
        /// Footprint scale: 1 is `Tuning.Stage.footprintWidth` by `footprintHeight`.
        public let scale: Double
        /// Sway amplitudes, already clamped to the room left in the cell.
        public let swayX: Double
        public let swayY: Double
        public let phase: Double

        public var size: CGSize {
            CGSize(width: Tuning.Stage.footprintWidth * scale, height: Tuning.Stage.footprintHeight * scale)
        }
    }

    public static func mode(width: Double) -> Mode { width <= Tuning.Stage.stripMaxWidth ? .strip : .row }

    /// The cozy window, or nil in strip mode (the room is too narrow for one).
    public static func window(size: CGSize, mode: Mode) -> CGRect? {
        guard mode == .row else { return nil }
        typealias T = Tuning.Stage
        let w = min(max(size.width * T.windowWidthFraction, T.windowMinWidth), size.width - 2 * T.margin)
        let h = max(size.height * T.windowHeightFraction, T.windowMinHeight)
        return CGRect(x: (size.width - w) / 2, y: T.windowTop, width: w, height: h)
    }

    /// The cozy lamp (shade and pole), or nil in strip mode: it stands beside the window in the upper part of the room,
    /// its pole ending at the window's bottom edge, so it never reaches a boss footprint (they start below the window).
    public static func lamp(size: CGSize, mode: Mode) -> CGRect? {
        guard let w = window(size: size, mode: mode) else { return nil }
        let half = Tuning.Stage.lampWidth / 2
        let x = min(max(size.width - 46, w.maxX + Tuning.Stage.margin + half), size.width - half - Tuning.Stage.margin)
        return CGRect(x: x - half, y: Tuning.Stage.lampTop, width: half * 2, height: max(w.maxY - Tuning.Stage.lampTop, 1))
    }

    /// The small rug under a boss in strip mode (row mode has one band across the stage).
    public static func rug(of slot: Slot) -> CGRect {
        let w = slot.size.width * 0.9, h = slot.size.height * 0.26
        return CGRect(x: slot.center.x - w / 2, y: slot.center.y + slot.size.height * 0.2, width: w, height: h)
    }

    /// One slot per boss. `avoidWindow` (row mode) keeps bosses below the window's bottom edge.
    public static func slots(size: CGSize, count: Int, avoidWindow: Bool = true) -> [Slot] {
        typealias T = Tuning.Stage
        guard count > 0 else { return [] }
        let mode = mode(width: size.width)
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: T.margin, dy: T.margin)
        var region = bounds
        if mode == .row {
            if avoidWindow, let w = window(size: size, mode: mode) {
                region.origin.y = w.maxY + T.windowGap
                region.size.height = bounds.maxY - region.origin.y
            }
            region.size.height -= T.shipReserve
        }
        region.size.height = max(region.height, 1)
        let n = Double(count)
        let cellW = mode == .row ? region.width / n : region.width
        let cellH = mode == .row ? region.height : region.height / n
        let scale = max(0.01, min(1, cellW / T.footprintWidth, cellH / T.footprintHeight))
        return (0..<count).map { i in
            let cell = mode == .row
                ? CGRect(x: region.minX + cellW * Double(i), y: region.minY, width: cellW, height: cellH)
                : CGRect(x: region.minX, y: region.minY + cellH * Double(i), width: cellW, height: cellH)
            let fw = T.footprintWidth * scale, fh = T.footprintHeight * scale
            return Slot(
                index: i,
                center: CGPoint(x: cell.midX, y: cell.midY),
                scale: scale,
                swayX: max(0, min(T.swayX, (cell.width - fw) / 2)),
                swayY: max(0, min(T.swayY, (cell.height - fh) / 2)),
                phase: Double(i) * 1.3
            )
        }
    }

    /// The slot's centre at time `t` seconds: its resting centre plus a slow lissajous sway, within its cell.
    public static func center(of slot: Slot, at t: Double) -> CGPoint {
        let a = 2 * Double.pi * t / Tuning.Stage.swayPeriod + slot.phase
        return CGPoint(x: slot.center.x + slot.swayX * sin(a), y: slot.center.y + slot.swayY * sin(a * 1.4 + 0.8))
    }

    public static func footprint(of slot: Slot, at t: Double) -> CGRect {
        let c = center(of: slot, at: t), s = slot.size
        return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height)
    }

    /// The boss under a click: the nearest centre within the pick radius (scaled with the boss), or nil.
    public static func pick(_ point: CGPoint, slots: [Slot], at t: Double) -> Int? {
        slots.compactMap { s -> (Int, Double)? in
            let c = center(of: s, at: t)
            let d = hypot(c.x - point.x, c.y - point.y)
            return d <= Tuning.Battle.pickRadius * s.scale ? (s.index, d) : nil
        }.min { $0.1 < $1.1 }?.0
    }
}
