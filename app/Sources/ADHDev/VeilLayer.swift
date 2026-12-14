import ADHDevCore
import AppKit
import SwiftUI

/// The summary card over a blurred block: an annotation, not a code line. Accent bar, italic sans, a lead glyph, and the
/// hint ("rename?", "comment stale?") as an amber outline. Your pieces are purple, Claude's blocks blue.
struct VeilCard: View {
    let kind: Veil.Kind
    let summary: String
    let hint: String?

    /// Your pieces purple, Claude's own blocks blue, and what a wishlang view hides: generated blue, prototype amber.
    private var tint: Color {
        switch kind {
        case .piece: Skin.purple
        case .claude, .generated: Skin.blue
        case .prototype: Skin.amber
        }
    }

    private var glyph: String {
        switch kind {
        case .piece: "◆"
        case .claude: "≈"
        case .generated, .prototype: "⚙"
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(glyph).font(Skin.sans(kind == .piece ? 9 : 13, .semibold)).foregroundStyle(tint)
            Text(summary).font(Skin.sans(Tuning.Veil.cardFontSize).italic()).foregroundStyle(tint.opacity(0.9)).lineLimit(1)
            if let hint {
                Text(hint).font(Skin.micro).foregroundStyle(Skin.amber)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Skin.amber.opacity(0.6), lineWidth: 1))
            }
        }
        .padding(.leading, 9).padding(.trailing, 11).padding(.vertical, 3)
        .background(Skin.bg.opacity(Tuning.Veil.cardCover))
        .overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: Tuning.Veil.cardBarWidth) }
        .clipShape(RoundedRectangle(cornerRadius: Tuning.Veil.cardRadius))
    }
}

/// What a dragged or V selection offers: its lines become one piece.
struct BlurPill: View {
    var body: some View {
        Text("◆ Blur as one · zf").font(Skin.sans(Tuning.Veil.pillFontSize, .semibold)).foregroundStyle(Skin.onAccent)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Skin.purple, in: Capsule())
    }
}

/// A band over the blurred lines: what is under it is blurred by the window server (a Core Image gaussian background
/// filter on the view's layer), and the band's own fill lets only `Tuning.Veil.opacity` of the code's ink through.
/// The fill is drawn, not set on the layer, so `cacheDisplay` snapshots show the dimming even though they drop the blur.
final class BlurBand: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        backgroundFilters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: Tuning.Veil.blurRadius])!]
        // A gaussian's output has no edge: unclipped, the filtered backdrop spills over the whole text view, every line and
        // the cards above included. Clipped, only the band's own lines blur.
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(Skin.bg).withAlphaComponent(1 - Tuning.Veil.opacity).setFill()
        bounds.fill()
    }

    /// Clicks go to the text under it: a click in a blurred block puts the cursor there, which shows it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A SwiftUI view over the text that lets the mouse through, unless it is a button.
final class OverlayHost<Content: View>: NSHostingView<Content> {
    var solid = false
    override func hitTest(_ point: NSPoint) -> NSView? { solid ? super.hitTest(point) : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The views the editor lays over its text for the veils: a band and a card per blurred block near the visible rect, and
/// the pill. A long file has dozens of blocks, and each band costs the window server a blur pass and each card a hosting
/// view, so only the blocks within a screen of what shows get theirs; scrolling brings in the rest.
@MainActor
final class VeilOverlay {
    private unowned let textView: CodeTextView
    private var shown: [Veil] = []
    private var pill: ClosedRange<Int>?
    private var onPill: (() -> Void)?
    /// The band and card of each veil in `shown` that is near the visible rect, by its index there.
    private var placed: [Int: [NSView]] = [:]
    private var pillView: NSView?
    private var caretView: NSView?
    private var width: CGFloat = 0

    init(textView: CodeTextView) { self.textView = textView }

    /// The blurred veils to show. Unchanged veils leave the views alone, but those that came near the visible rect get theirs.
    func show(_ veils: [Veil]) {
        let width = textView.bounds.width
        guard veils != shown || width != self.width else { return place() }
        shown = veils
        self.width = width
        placed.values.joined().forEach { $0.removeFromSuperview() }
        placed = [:]
        place()
        placePill()
        textView.redraw()
    }

    /// The text scrolled: blocks coming near the visible rect get their views, those far from it lose them.
    func scrolled() { place() }

    private func place() {
        let visible = textView.visibleRect
        let near = visible.insetBy(dx: 0, dy: -visible.height)
        for (i, v) in shown.enumerated() {
            let first = textView.rowRect(line: v.from), last = textView.rowRect(line: v.to)
            let rect = NSRect(x: 0, y: first.minY, width: width, height: last.maxY - first.minY)
            if !rect.intersects(near) {
                placed.removeValue(forKey: i)?.forEach { $0.removeFromSuperview() }
            } else if placed[i] == nil {
                placed[i] = views(v, band: rect)
            }
        }
    }

    private func views(_ v: Veil, band rect: NSRect) -> [NSView] {
        let band = BlurBand(frame: rect)
        // Below every other overlay: the cards, the caret and the pill stay sharp over the blur.
        textView.addSubview(band, positioned: .below, relativeTo: nil)
        guard let summary = v.summary else { return [band] }
        let rowH = Skin.codeLineH
        let inset = CGFloat(Tuning.Veil.cardInset), trail = CGFloat(Tuning.Veil.cardTrail)
        // The card is as tall as its text, centred on the row, so the host is taller than the row to hold it.
        let pad: CGFloat = 4
        let host = OverlayHost(rootView: VeilCard(kind: v.kind, summary: summary, hint: v.hint)
            .frame(width: max(0, width - inset - trail), height: rowH + 2 * pad, alignment: .leading))
        host.frame = NSRect(x: inset, y: rect.minY - pad, width: max(0, width - inset - trail), height: rowH + 2 * pad)
        // Over the bands, under the caret and the pill.
        if let top = caretView ?? pillView { textView.addSubview(host, positioned: .below, relativeTo: top) } else { textView.addSubview(host) }
        return [band, host]
    }

    /// The caret in a block that is blurred by hand stays sharp, over the blur and the card, as the design draws it.
    func showCaret(_ rect: NSRect?, line: Int, color: NSColor) {
        caretView?.removeFromSuperview()
        caretView = nil
        guard let rect, shown.contains(where: { $0.from <= line && line <= $0.to }) else { return }
        let v = NSView(frame: rect)
        v.wantsLayer = true
        v.layer?.backgroundColor = color.cgColor
        textView.addSubview(v)
        caretView = v
    }

    /// The pill at the end of a selection's last row.
    func showPill(lines: ClosedRange<Int>?, action: @escaping () -> Void) {
        onPill = action
        guard lines != pill else { return }
        pill = lines
        placePill()
    }

    private func placePill() {
        pillView?.removeFromSuperview()
        pillView = nil
        guard let pill else { return }
        let host = OverlayHost(rootView: BlurPill().onTapGesture { [weak self] in self?.onPill?() })
        host.solid = true
        let size = host.fittingSize
        let row = textView.rowRect(line: pill.upperBound)
        host.frame = NSRect(x: textView.bounds.width - CGFloat(Tuning.Veil.pillTrail) - size.width, y: row.midY - size.height / 2, width: size.width, height: size.height)
        textView.addSubview(host)
        pillView = host
    }
}

/// A menu item that runs a closure.
final class BlockItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("unused") }

    @objc private func fire() { run() }
}
