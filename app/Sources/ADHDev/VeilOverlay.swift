import ADHDevCore
import AppKit
import CoreImage
import QuartzCore

/// Blur for the veils of the open file, as views laid over the text view: the text, its selection and its undo stay the
/// editor's own. Each blurred block is a layer whose background is a Core Image gaussian blur of what lies under it, plus
/// a card with Claude's summary. Both ignore the mouse except the card, which turns the block sharp.
final class VeilOverlay {
    private weak var textView: CodeTextView?
    private var views: [NSView] = []
    /// What the views on screen were built from; an unchanged layout is left alone.
    private var built: [String] = []
    private(set) var veils: [Veil] = []
    private(set) var state = VeilState()
    private(set) var skin: Skin?
    var onToggle: ((Veil) -> Void)?

    init(textView: CodeTextView) { self.textView = textView }

    func update(veils: [Veil], state: VeilState, skin: Skin) {
        self.veils = veils
        self.state = state
        self.skin = skin
        layout()
    }

    /// Whether `veil` is blurred with the caret where it is now.
    func isBlurred(_ veil: Veil) -> Bool { state.isBlurred(veil, caretLine: caretLine()) }

    private func caretLine() -> Int? {
        guard let tv = textView else { return nil }
        return TextLines.line(containing: tv.selectedRange().location, starts: tv.lineStarts)
    }

    /// Places a blur and a card for every blurred veil. Called on every change of text, selection, size and state.
    func layout() {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, let skin else { return }
        var frames: [(veil: Veil, rect: NSRect, first: NSRect)] = []
        let starts = tv.lineStarts
        let length = (tv.string as NSString).length
        let caret = caretLine()
        for v in veils where v.to < starts.count && state.isBlurred(v, caretLine: caret) {
            let from = starts[v.from]
            let to = v.to + 1 < starts.count ? starts[v.to + 1] : length
            guard to > from else { continue }
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: from, length: to - from), actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            rect.origin.x = 0
            rect.size.width = tv.bounds.width
            rect.origin.y += tv.textContainerOrigin.y
            var first = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            first.origin.y += tv.textContainerOrigin.y
            frames.append((v, rect, first))
        }
        let key = frames.map { "\($0.veil.sig)|\($0.rect)|\($0.veil.summary ?? "")|\($0.veil.hint ?? "")" } + ["\(skin.ink.bg)"]
        guard key != built else { return }
        built = key
        views.forEach { $0.removeFromSuperview() }
        views = []
        for f in frames {
            let blur = BlurView(frame: f.rect, fill: NSColor(skin.ink.bg).withAlphaComponent(1 - Tuning.Veil.opacity))
            tv.addSubview(blur)
            views.append(blur)
            guard f.veil.summary != nil || f.veil.hint != nil else { continue }
            let veil = f.veil
            let indent = Self.indentWidth(of: tv.string, line: veil.from, starts: starts)
            let card = VeilCard(kind: veil.kind, summary: veil.summary, hint: veil.hint, skin: skin) { [weak self] in self?.onToggle?(veil) }
            let x = tv.textContainerOrigin.x + (tc.lineFragmentPadding) + indent
            card.frame = NSRect(x: x, y: f.first.minY + 1, width: min(card.fitting, max(60, tv.bounds.width - x - 12)), height: f.first.height - 2)
            tv.addSubview(card)
            card.needsDisplay = true
            views.append(card)
        }
    }

    /// The width of a line's leading whitespace, so the card lines up with the code it covers (a tab counts as four spaces).
    private static func indentWidth(of text: String, line: Int, starts: [Int]) -> CGFloat {
        let ns = text as NSString
        guard line < starts.count else { return 0 }
        var columns = 0
        var i = starts[line]
        while i < ns.length {
            let c = ns.character(at: i)
            if c == 0x20 { columns += 1 } else if c == 0x09 { columns += 4 } else { break }
            i += 1
        }
        return CGFloat(columns) * (" " as NSString).size(withAttributes: [.font: CodeTextView.font]).width
    }
}

/// A gaussian blur of whatever is drawn under it. Clicks fall through to the text.
final class BlurView: NSView {
    init(frame: NSRect, fill: NSColor) {
        super.init(frame: frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.backgroundFilters = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: Tuning.Veil.blurRadius]).map { [$0] }
        // The filter blurs everything under the layer unless the layer clips to its frame.
        layer?.masksToBounds = true
        layer?.backgroundColor = fill.cgColor
    }

    required init?(coder: NSCoder) { fatalError("unused") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The one-line card over a blurred block: an accent bar, the summary, and a hint when the name or the comment
/// does not agree with it. A click turns the block sharp.
final class VeilCard: NSView {
    private let text: NSAttributedString
    private let skin: Skin
    private let accent: NSColor
    private let action: () -> Void
    private let barWidth = Tuning.Veil.cardBarWidth
    private let pad: CGFloat = 8
    override var isFlipped: Bool { true }

    init(kind: Veil.Kind, summary: String?, hint: String?, skin: Skin, action: @escaping () -> Void) {
        self.skin = skin
        self.action = action
        let font = NSFont.systemFont(ofSize: Tuning.Veil.cardFontSize, weight: .regular)
        self.accent = NSColor(kind == .piece ? skin.ink.xp : skin.ink.primary)
        let out = NSMutableAttributedString()
        if let summary {
            out.append(NSAttributedString(string: kind == .piece ? "◆ " : "≈ ", attributes: [.font: font, .foregroundColor: accent]))
            out.append(NSAttributedString(string: summary, attributes: [.font: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), .foregroundColor: NSColor(skin.ink.ink)]))
        }
        if let hint {
            out.append(NSAttributedString(string: (summary == nil ? "" : "  ") + hint, attributes: [.font: font, .foregroundColor: NSColor(skin.ink.warn)]))
        }
        text = out
        super.init(frame: .zero)
        wantsLayer = true
        toolTip = "Show the code"
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    var fitting: CGFloat { ceil(text.size().width) + barWidth + pad * 2 }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(skin.ink.bg).withAlphaComponent(0.94).setFill()
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4)
        shape.fill()
        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: barWidth, height: bounds.height), xRadius: 1.5, yRadius: 1.5).fill()
        let size = text.size()
        text.draw(with: NSRect(x: barWidth + pad, y: (bounds.height - size.height) / 2, width: bounds.width - barWidth - pad * 1.5, height: size.height),
                  options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
    }

    override func mouseDown(with event: NSEvent) { action() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// "Blur as one", offered after dragging a selection over lines: a click makes the selection a piece.
final class PiecePill: NSView {
    private let text: NSAttributedString
    private let skin: Skin
    private let action: () -> Void
    override var isFlipped: Bool { true }

    init(skin: Skin, action: @escaping () -> Void) {
        self.skin = skin
        self.action = action
        text = NSAttributedString(string: "◆ Blur as one", attributes: [
            .font: NSFont.systemFont(ofSize: Tuning.Veil.cardFontSize - 1, weight: .semibold), .foregroundColor: NSColor(skin.ink.xp)])
        super.init(frame: .zero)
        frame.size = NSSize(width: ceil(text.size().width) + 20, height: 22)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(skin.ink.bg).setFill()
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
        shape.fill()
        NSColor(skin.ink.xp).withAlphaComponent(0.7).setStroke()
        shape.stroke()
        text.draw(at: NSPoint(x: 10, y: (bounds.height - text.size().height) / 2))
    }

    override func mouseDown(with event: NSEvent) { action() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
