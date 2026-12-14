import ADHDevCore
import AppKit
import SwiftUI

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

/// Draws the pseudocode marks at their line and column, in the code's font and coloured like code. A mark wider than the
/// editor wraps onto the rows of the run it stands over and ends in … on the last one, so nothing runs past the right
/// edge, whatever the window's width. Lets every click through.
final class PseudoInkView: NSView {
    var marks: [PseudoLayout.Mark] = [] { didSet { needsDisplay = true } }
    weak var textView: CodeTextView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let tv = textView else { return }
        let pad = tv.textContainer?.lineFragmentPadding ?? 0
        let x0 = tv.textContainerOrigin.x + pad
        // Where the code's own lines end in …: the text container's right edge.
        let right = tv.textContainerOrigin.x + (tv.textContainer?.size.width ?? tv.bounds.width) - pad
        for m in marks {
            let row = tv.rowRect(line: m.line)
            let x = x0 + CGFloat(m.col) * Skin.codeCharW
            let width = right - x
            guard width > Skin.codeCharW, row.intersects(dirtyRect) || row.offsetBy(dx: 0, dy: row.height * CGFloat(m.rows - 1)).intersects(dirtyRect) else { continue }
            let s = Self.attributed(m, rowHeight: row.height)
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            let most = row.height * CGFloat(max(1, m.rows))
            let fit = s.boundingRect(with: NSSize(width: width, height: most), options: options)
            let height = min(most, max(row.height, (fit.height / row.height).rounded(.up) * row.height))
            // A backing as wide as the text, so the blurred code does not show through the letters.
            if m.style != .note, m.style != .outline {
                NSColor(Skin.bg).withAlphaComponent(Tuning.Veil.markCover).setFill()
                NSRect(x: x - 3, y: row.minY + 1, width: min(fit.width, width) + 6, height: height - 2).fill()
            }
            s.draw(with: NSRect(x: x, y: row.minY, width: width, height: height), options: options)
        }
    }

    private static func color(_ k: PseudoInk.Kind) -> NSColor {
        let c: Color = switch k {
        case .keyword: Skin.purple
        case .code: Skin.blue
        case .string: Skin.green
        case .number: Skin.amber
        case .quiet: Skin.faint
        }
        return NSColor(c)
    }

    /// The mark's text, one row per line of the editor and wrapped at word ends.
    static func attributed(_ m: PseudoLayout.Mark, rowHeight: CGFloat) -> NSAttributedString {
        let s = NSMutableAttributedString(attributedString: attributed(m))
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = rowHeight
        p.maximumLineHeight = rowHeight
        p.lineBreakMode = .byWordWrapping
        let font = m.style == .section ? Skin.nsMono(12.5, .bold) : Skin.codeNS
        s.addAttributes([.paragraphStyle: p, .baselineOffset: (rowHeight - (font.ascender - font.descender)) / 2], range: NSRange(location: 0, length: s.length))
        return s
    }

    static func attributed(_ m: PseudoLayout.Mark) -> NSAttributedString {
        let font = Skin.codeNS
        switch m.style {
        case .section:
            return NSAttributedString(string: m.text, attributes: [.font: Skin.nsMono(12.5, .bold), .foregroundColor: NSColor(Skin.ink)])
        case .note:
            return NSAttributedString(string: m.text, attributes: [.font: font, .foregroundColor: NSColor(Skin.amber)])
        case .outline:
            return NSAttributedString(string: m.text, attributes: [.font: font, .foregroundColor: NSColor(Skin.dim)])
        case .head, .step:
            let s = NSMutableAttributedString(string: m.text, attributes: [.font: font, .foregroundColor: NSColor(Skin.soft)])
            for span in PseudoInk.spans(m.text) { s.addAttribute(.foregroundColor, value: color(span.kind), range: span.range) }
            // A head's outline, after the two spaces that part it from the declaration.
            if m.style == .head, let sp = m.text.range(of: "  ") {
                s.addAttribute(.foregroundColor, value: NSColor(Skin.dim), range: NSRange(sp.lowerBound..., in: m.text))
            }
            return s
        }
    }
}

/// The views the editor lays over its text for the pseudocode: a blur band per blurred run near the visible rect, one ink
/// view for every mark, the caret and the pill. A long file has dozens of runs and each band costs the window server a
/// blur pass, so only the runs within a screen of what shows get theirs; scrolling brings in the rest.
@MainActor
final class VeilOverlay {
    private unowned let textView: CodeTextView
    private var shown = PseudoLayout()
    private var pill: ClosedRange<Int>?
    private var onPill: (() -> Void)?
    /// The band of each blurred run in `shown` that is near the visible rect, by its index in `shown.bands`.
    private var placed: [Int: BlurBand] = [:]
    private lazy var ink: PseudoInkView = {
        let v = PseudoInkView(frame: textView.bounds)
        v.textView = textView
        v.autoresizingMask = [.width, .height]
        return v
    }()
    private var pillView: NSView?
    private var caretView: NSView?
    private var width: CGFloat = 0

    init(textView: CodeTextView) { self.textView = textView }

    /// The layout to show. An unchanged one leaves the views alone, but runs that came near the visible rect get their bands.
    func show(_ layout: PseudoLayout) {
        let width = textView.bounds.width
        guard layout != shown || width != self.width else { return place() }
        shown = layout
        self.width = width
        placed.values.forEach { $0.removeFromSuperview() }
        placed = [:]
        if ink.superview == nil { textView.addSubview(ink) }
        ink.marks = layout.marks
        place()
        placePill()
        textView.redraw()
    }

    /// The text scrolled: runs coming near the visible rect get their bands, those far from it lose them.
    func scrolled() { place() }

    private func place() {
        let visible = textView.visibleRect
        let near = visible.insetBy(dx: 0, dy: -visible.height)
        for (i, r) in shown.bands.enumerated() {
            let first = textView.rowRect(line: r.lowerBound), last = textView.rowRect(line: r.upperBound)
            let rect = NSRect(x: 0, y: first.minY, width: width, height: last.maxY - first.minY)
            if !rect.intersects(near) {
                placed.removeValue(forKey: i)?.removeFromSuperview()
            } else if placed[i] == nil {
                let band = BlurBand(frame: rect)
                // Below every other overlay: the pseudocode, the caret and the pill stay sharp over the blur.
                textView.addSubview(band, positioned: .below, relativeTo: nil)
                placed[i] = band
            }
        }
    }

    /// The caret in a blurred run stays sharp, over the blur and the pseudocode.
    func showCaret(_ rect: NSRect?, line: Int, color: NSColor) {
        caretView?.removeFromSuperview()
        caretView = nil
        guard let rect, shown.bands.contains(where: { $0.contains(line) }) else { return }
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
