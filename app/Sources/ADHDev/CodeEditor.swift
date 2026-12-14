import ADHDevCore
import AppKit
import SwiftUI

/// The editor: an NSTextView on TextKit 1 (the ruler and the bracket marks need a layout manager) inside a scroll view,
/// with a line-number gutter. All colours and the font come from `Skin`.
struct CodeEditor: NSViewRepresentable {
    let model: WorkbenchModel
    let keys: EditorKeys

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: NSViewRepresentableContext<CodeEditor>) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        let tv = CodeTextView(usingTextLayoutManager: false)
        tv.model = model
        model.editor = tv
        tv.keys = keys
        keys.reset()
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        // Long lines end in … at the column's edge instead of wrapping (the paragraph style truncates), so every line stays
        // one row high, as in the design.
        // ponytail: no sideways scroll, so the end of a long line is hidden; add a horizontal scroller if that bites.
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: Skin.editorW - Skin.gutterW, height: CGFloat.greatestFiniteMagnitude)
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.font = CodeTextView.font
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.defaultParagraphStyle = CodeTextView.paragraph
        tv.typingAttributes = CodeTextView.base
        // Set once: `textColor` recolours every character and the skin's colours are constants.
        tv.textColor = NSColor(Skin.ink)
        tv.caretBar = NSColor(Skin.blue)
        tv.caretBlock = NSColor(Skin.blue).withAlphaComponent(0.45)
        tv.visualColor = NSColor(Skin.selection)
        tv.backgroundColor = NSColor(Skin.bg)
        tv.currentLineColor = NSColor(Skin.focusTint)
        tv.bracketColor = NSColor(Skin.ink).withAlphaComponent(0.18)
        tv.selectedTextAttributes = [.backgroundColor: NSColor(Skin.selection)]
        scroll.documentView = tv

        let ruler = LineRuler(textView: tv, model: model)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.ruler = ruler
        scroll.contentView.postsBoundsChangedNotifications = true
        let report: (Notification) -> Void = { [model, weak scroll] _ in
            ruler.needsDisplay = true
            if let scroll {
                MainActor.assumeIsolated {
                    model.scrollY = scroll.contentView.bounds.origin.y
                    model.scrolled(.init(offset: scroll.contentView.bounds.minY, height: scroll.contentView.bounds.height))
                    (scroll.documentView as? CodeTextView)?.veilOverlay.scrolled()
                }
            }
        }
        context.coordinator.scrollObservers = [
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main, using: report),
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main, using: report),
        ]
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.scrollObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func updateNSView(_ scroll: NSScrollView, context: NSViewRepresentableContext<CodeEditor>) {
        guard let tv = scroll.documentView as? CodeTextView, let storage = tv.textStorage else { return }
        let projection = model.projection
        tv.isEditable = projection == nil
        let display = projection?.text ?? model.text
        // `shown` is what the text view holds, kept as a Swift string: comparing with the view's bridged `string` is slow.
        if display != context.coordinator.shown || (tv.string as NSString).length != display.utf16.count {
            tv.string = display
            tv.undoManager?.removeAllActions()
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.refreshLineStarts()
            context.coordinator.shown = display
            context.coordinator.painted = nil
        }
        // Attributes are laid on again only when what they show changed: a caret move or a keystroke changes neither (the
        // typed text keeps its neighbours' colours until the new tokens are in), and a repaint lays the whole text out.
        let key = Coordinator.PaintKey(projected: projection?.text, tokens: model.tokens, diagnostics: model.diagnostics)
        if context.coordinator.painted != key {
            context.coordinator.painted = key
            context.coordinator.hinted = nil
            if let projection { paint(projection, storage) } else { paint(storage) }
        }
        // Inlay hints make room for themselves by kerning the character before them; the text stays the file's.
        let hints = projection == nil ? model.intel.hints : []
        if context.coordinator.hinted != hints {
            context.coordinator.hinted = hints
            tv.showHints(hints)
        }
        // The cards at the caret follow what the server answered.
        _ = (model.intel.completion?.index, model.intel.completion?.shown.count, model.intel.signature, model.intel.list?.index, model.intel.list?.rows.count)
        tv.intelOverlay.place()
        tv.veilOverlay.show(projection == nil && !model.veilState.all ? model.blurredVeils : [])
        if let sel = model.pendingSelection, NSMaxRange(sel) <= storage.length {
            model.pendingSelection = nil
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(sel)
            tv.scrollRangeToVisible(sel)
            if model.pendingScrollY == nil { tv.showFindIndicator(for: NSRange(location: sel.location, length: min(1, storage.length - sel.location))) }
        }
        if let y = model.pendingScrollY {
            model.pendingScrollY = nil
            if let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
            let clip = scroll.contentView
            let max = Swift.max(0, tv.frame.height - clip.bounds.height)
            // x stays: the gutter is a content inset, so the leftmost scroll position is not 0.
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: Swift.min(Swift.max(0, y), max)))
            scroll.reflectScrolledClipView(clip)
        }
        if let target = model.scrollTarget {
            model.scrollTarget = nil
            // Not clip.scroll(to:): a jump this far into unlaid text sends the text view's height creeping until it hangs the app.
            tv.scrollToVisible(NSRect(x: 0, y: target, width: 1, height: scroll.contentView.bounds.height))
        }
        // The marks, the blame and the blur redraw when the daemon's answer (or another source's state) arrives.
        _ = model.markSources
        _ = model.caretText
        context.coordinator.ruler?.needsDisplay = true
        // Only what shows: marking the whole view dirty lays out the whole text.
        tv.setNeedsDisplay(tv.visibleRect)
    }

    /// Token colours and diagnostic underlines, as attributes over the plain text.
    private func paint(_ storage: NSTextStorage) {
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(CodeTextView.base, range: all)
        for t in model.tokens where NSMaxRange(t.range) <= storage.length {
            storage.addAttribute(.foregroundColor, value: NSColor(Skin.token(t.kind)), range: t.range)
        }
        let starts = model.lineStarts
        for d in model.diagnostics {
            let start = TextLines.offset(line: d.line, character: d.character, starts: starts, length: storage.length)
            var end = TextLines.offset(line: d.endLine, character: d.endCharacter, starts: starts, length: storage.length)
            if end <= start { end = min(start + 1, storage.length) }
            guard end > start else { continue }
            storage.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                   .underlineColor: NSColor(d.severity == 1 ? Skin.red : Skin.amber),
                                   .toolTip: d.message], range: NSRange(location: start, length: end - start))
        }
        storage.endEditing()
    }

    /// Pseudo rows: summaries in a reading face with their marks muted, the file's own line in the primary colour,
    /// gap rows quiet, and code rows with their token colours.
    private func paint(_ p: Projection, _ storage: NSTextStorage) {
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(CodeTextView.base, range: all)
        let starts = model.lineStarts, tokens = model.tokens
        let summaryFont = Skin.nsSans(13.5)
        for row in p.rows where NSMaxRange(row.range) <= storage.length {
            switch row.kind {
            case .summary, .gap:
                let isGap: Bool = if case .gap = row.kind { true } else { false }
                let ink = isGap ? Skin.dim : row.depth == 0 ? Skin.blue : Skin.ink
                storage.addAttributes([.foregroundColor: NSColor(ink), .font: isGap ? CodeTextView.font : summaryFont], range: row.range)
                storage.addAttributes([.foregroundColor: NSColor(Skin.dim), .font: CodeTextView.font],
                                      range: NSRange(location: row.range.location, length: min(row.markLength, row.range.length)))
            case .code:
                storage.addAttribute(.foregroundColor, value: NSColor(Skin.ink).withAlphaComponent(0.75), range: row.range)
                guard row.line < starts.count else { continue }
                let src = NSRange(location: starts[row.line], length: row.range.length)
                // Tokens are sorted by start; the first that can touch this line, by binary search.
                var lo = 0, hi = tokens.count
                while lo < hi { let mid = (lo + hi) / 2; if NSMaxRange(tokens[mid].range) <= src.location { lo = mid + 1 } else { hi = mid } }
                var i = lo
                while i < tokens.count, tokens[i].range.location < NSMaxRange(src) {
                    let part = NSIntersectionRange(tokens[i].range, src)
                    if part.length > 0 {
                        storage.addAttribute(.foregroundColor, value: NSColor(Skin.token(tokens[i].kind)),
                                             range: NSRange(location: row.range.location + part.location - src.location, length: part.length))
                    }
                    i += 1
                }
            }
        }
        storage.endEditing()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: WorkbenchModel
        weak var ruler: LineRuler?
        var scrollObservers: [Any] = []
        /// What the text storage's attributes were last painted from.
        struct PaintKey: Equatable {
            let projected: String?
            let tokens: [Syntax.Highlight]
            let diagnostics: [LSPClient.Diagnostic]
        }
        var painted: PaintKey?
        var hinted: [LSP.PlacedHint]?
        var shown = ""
        init(model: WorkbenchModel) { self.model = model }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? CodeTextView, tv.isEditable else { return }
            tv.refreshLineStarts()
            MainActor.assumeIsolated {
                model.edited(tv.string)
                shown = model.text
            }
            ruler?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ n: Notification) {
            guard let tv = n.object as? CodeTextView else { return }
            MainActor.assumeIsolated { model.caretMoved(to: tv.selectedRange().location) }
            tv.markBrackets()
            tv.redraw()
        }
    }
}

final class CodeTextView: NSTextView {
    static let font = Skin.codeNS
    /// Every line is `Skin.codeLineH` tall, its text centred in it.
    static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = Skin.codeLineH
        p.maximumLineHeight = Skin.codeLineH
        // One row per line: a line that does not fit ends in …, as `lineLimit(1)` does in the design.
        p.lineBreakMode = .byTruncatingTail
        return p
    }()
    static let base: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor(Skin.ink), .paragraphStyle: paragraph,
        .baselineOffset: (Skin.codeLineH - (font.ascender - font.descender)) / 2,
    ]
    weak var model: WorkbenchModel?
    /// The vim layer; see `EditorVim.swift`.
    weak var keys: EditorKeys?
    /// The language server's cards at the caret; see `IntelViews.swift`.
    lazy var intelOverlay = IntelOverlay(textView: self)
    /// The inlay hints laid into the text, each after the character before its offset.
    private(set) var shownHints: [LSP.PlacedHint] = []
    /// The blur bands, cards and the "Blur as one" pill laid over the text; see `VeilLayer.swift`.
    lazy var veilOverlay = VeilOverlay(textView: self)
    /// The line visual line mode started on.
    var visualAnchor: Int?
    /// The column j and k keep.
    var goalColumn: Int?
    var currentLineColor = NSColor.clear
    var bracketColor = NSColor.clear
    var caretBar = NSColor.clear
    var caretBlock = NSColor.clear
    var visualColor = NSColor.clear
    /// UTF-16 offset of each line's start; the gutter reads it on every scroll.
    private(set) var lineStarts = [0]

    func refreshLineStarts() { lineStarts = TextLines.starts(string) }

    /// The rect of the caret's line, in view coordinates.
    private func caretLineRect() -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        let glyphs = lm.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        var rect = glyphs.length == 0 ? lm.extraLineFragmentRect : lm.boundingRect(forGlyphRange: glyphs, in: tc)
        if rect.height == 0 { rect.size.height = Self.font.boundingRectForFont.height }
        rect.origin.x = 0
        rect.size.width = bounds.width
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let model, model.projection == nil {
            let sources = model.markSources
            let first = max(0, Int((rect.minY - textContainerOrigin.y) / Skin.codeLineH))
            let last = min(lineStarts.count - 1, Int((rect.maxY - textContainerOrigin.y) / Skin.codeLineH))
            if first <= last {
                for l in first...last {
                    guard let tint = sources.lazy.compactMap({ $0.tint(line: l) }).first else { continue }
                    NSColor(tint).setFill()
                    rowRect(line: l).fill()
                }
            }
        }
        if let lines = visualLines {
            visualColor.setFill()
            for l in lines where l != caretLine { rowRect(line: l).fill() }
        }
        if selectedRange().length == 0, let r = caretLineRect() {
            currentLineColor.setFill()
            r.fill()
        }
    }

    /// The caret is drawn by `drawCaret`, over the text.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if keys == nil { super.drawInsertionPoint(in: rect, color: color, turnedOn: flag) }
    }

    /// Typed text never takes the room an inlay hint made after the character it follows.
    override var typingAttributes: [NSAttributedString.Key: Any] {
        get { super.typingAttributes.filter { $0.key != .kern } }
        set { super.typingAttributes = newValue.filter { $0.key != .kern } }
    }

    private static let hintFont = Skin.nsMono(CGFloat(Tuning.Intel.hintFontSize))

    /// The room a hint takes: its label and the chip's padding.
    private static func hintWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: hintFont]).width + 2 * CGFloat(Tuning.Intel.hintPad)
    }

    /// Lays the hints in: the character before each is kerned by the hint's width (attributes, not text, so offsets and
    /// motions are the file's), and `drawHints` paints the labels in that room. The last ones' room goes first.
    func showHints(_ hints: [LSP.PlacedHint]) {
        guard let storage = textStorage else { return }
        let length = storage.length
        let valid = hints.filter { $0.offset > 0 && $0.offset < length }
        storage.beginEditing()
        storage.enumerateAttribute(.kern, in: NSRange(location: 0, length: length)) { v, r, _ in
            if v != nil { storage.removeAttribute(.kern, range: r) }
        }
        for h in valid { storage.addAttribute(.kern, value: Self.hintWidth(h.text), range: NSRange(location: h.offset - 1, length: 1)) }
        storage.endEditing()
        shownHints = valid
        setNeedsDisplay(visibleRect)
    }

    /// Each hint's label, faint on a chip, in the room before its offset's glyph.
    private func drawHints(in dirty: NSRect) {
        guard !shownHints.isEmpty, let lm = layoutManager else { return }
        let pad = CGFloat(Tuning.Intel.hintPad)
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.hintFont, .foregroundColor: NSColor(Skin.dim)]
        for h in shownHints {
            let row = rowRect(line: TextLines.line(containing: h.offset, starts: lineStarts))
            guard row.intersects(dirty) else { continue }
            let g = lm.glyphIndexForCharacter(at: h.offset)
            let x = textContainerOrigin.x + lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x
            let w = Self.hintWidth(h.text)
            guard x <= bounds.width else { continue }
            NSColor(Skin.chipFill).setFill()
            NSBezierPath(roundedRect: NSRect(x: x - w + 1, y: row.minY + 3, width: w - 2, height: row.height - 6), xRadius: 3, yRadius: 3).fill()
            let label = NSAttributedString(string: h.text, attributes: attrs)
            label.draw(at: NSPoint(x: x - w + pad, y: row.minY + (row.height - label.size().height) / 2))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawHints(in: dirtyRect)
        drawCaret()
        drawEndTexts(in: dirtyRect)
        drawCaretText()
    }

    /// The caret line's trailing text (the blame), right-aligned over the end of the line on a fade, as the design draws it.
    private func drawCaretText() {
        // As the design: no blame while a selection is made (the pill sits there) or while typing.
        guard selectedRange().length == 0, visualAnchor == nil, keys?.vim.mode != .insert, let text = model?.caretText, let r = caretLineRect() else { return }
        let pad: CGFloat = 24, trail: CGFloat = 8
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: text, attributes: [.font: Skin.nsSans(11), .foregroundColor: NSColor(Skin.faint), .paragraphStyle: style,
                                                                             .kern: CGFloat(Tuning.Marks.caretTextKern)])
        let width = min(CGFloat(Tuning.Marks.caretTextW), label.size().width + pad + trail)
        let box = NSRect(x: bounds.width - width, y: r.minY, width: width, height: Skin.codeLineH)
        let bg = NSColor(Skin.bg)
        NSGradient(colors: [bg.withAlphaComponent(0), bg, bg])?.draw(in: box, angle: 0)
        let h = label.size().height
        label.draw(in: NSRect(x: box.minX + pad, y: box.minY + (box.height - h) / 2, width: width - pad - trail, height: h))
    }

    /// `✦ Name` at the end of a line, right-aligned in blue: the names the next cycle will generate. Not under a blur.
    private func drawEndTexts(in dirty: NSRect) {
        guard let model, model.projection == nil else { return }
        let sources = model.markSources
        let first = max(0, Int((dirty.minY - textContainerOrigin.y) / Skin.codeLineH))
        let last = min(lineStarts.count - 1, Int((dirty.maxY - textContainerOrigin.y) / Skin.codeLineH))
        guard first <= last else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        for line in first...last {
            guard let text = sources.lazy.compactMap({ $0.endText(line: line) }).first,
                  !(model.veil(covering: line).map(model.isBlurred) ?? false) else { continue }
            let label = NSAttributedString(string: text, attributes: [.font: Skin.nsSans(11.5), .paragraphStyle: style, .kern: CGFloat(Tuning.Marks.caretTextKern),
                                                                      .foregroundColor: NSColor(Skin.blue.opacity(Tuning.Wish.pendingAlpha))])
            let size = label.size()
            let row = rowRect(line: line)
            label.draw(at: NSPoint(x: bounds.width - CGFloat(Tuning.Wish.pendingTrail) - size.width, y: row.minY + (row.height - size.height) / 2))
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // The bands and cards span the text's width.
        if model != nil { veilOverlay.show(shownVeils) }
    }

    /// Right-click: blur the selection as one piece, blur or show the block under the pointer, remove the piece. The usual
    /// text menu stays below them.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        guard let model, keys != nil, model.projection == nil else { return menu }
        let line = Int(max(0, convert(event.locationInWindow, from: nil).y - textContainerOrigin.y) / Skin.codeLineH)
        var items: [NSMenuItem] = []
        if let r = visualLines, r.contains(line) { items.append(BlockItem("Blur selection as one piece") { [weak self] in self?.blurSelection() }) }
        if let v = model.veil(covering: line) {
            items.append(BlockItem(model.isBlurred(v) ? "Unblur" : "Blur") { [weak model] in model?.toggle(v) })
            if v.kind == .piece { items.append(BlockItem("Remove piece") { [weak model] in model?.removePiece(at: line) }) }
        }
        guard !items.isEmpty else { return menu }
        let out = menu ?? NSMenu()
        if !out.items.isEmpty { out.insertItem(.separator(), at: 0) }
        for (i, item) in items.enumerated() { out.insertItem(item, at: i) }
        return out
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        goalColumn = nil
        setNeedsDisplay(visibleRect)
    }

    /// The editor owns the keyboard in Code and Review.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, !(w.firstResponder is NSText) else { return }
            w.makeFirstResponder(self)
        }
    }

    // MARK: Keys

    /// Normal and visual mode take every key; insert mode hands typing back to the text view.
    override func keyDown(with event: NSEvent) {
        defer { syncMode() }
        // An open list or completion takes the keys first.
        if model?.projection == nil, !hasMarkedText(), model?.lanes.key(event) == true { return }
        if model?.projection == nil, !hasMarkedText(), model?.intel.key(event, in: self) == true { return }
        guard let keys, model?.projection == nil, !hasMarkedText(), keys.handle(event, in: self) else {
            super.keyDown(with: event)
            model?.intel.typed(event, in: self)
            return
        }
    }

    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let caret = selectedRange().location
        let lineStart = ns.lineRange(for: NSRange(location: caret, length: 0)).location
        insertText(EditActions.newline(after: ns.substring(with: NSRange(location: lineStart, length: caret - lineStart))), replacementRange: selectedRange())
    }

    override func insertTab(_ sender: Any?) { insertText(EditActions.indent, replacementRange: selectedRange()) }

    override func insertBacktab(_ sender: Any?) { editLines { $0.map(EditActions.outdent) } }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "/": editLines(EditActions.toggleComment)
        case "f":
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            performTextFinderAction(item)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Rewrites the selected lines as one undoable edit.
    private func editLines(_ transform: ([String]) -> [String]) {
        let ns = string as NSString
        let range = ns.lineRange(for: selectedRange())
        let text = ns.substring(with: range)
        let trailing = text.hasSuffix("\n")
        var lines = text.components(separatedBy: "\n")
        if trailing { lines.removeLast() }
        let new = transform(lines).joined(separator: "\n") + (trailing ? "\n" : "")
        guard shouldChangeText(in: range, replacementString: new) else { return }
        replaceCharacters(in: range, with: new)
        didChangeText()
        setSelectedRange(NSRange(location: range.location, length: (new as NSString).length - (trailing ? 1 : 0)))
    }

    // MARK: Mouse

    /// In the pseudo view a click on a summary or gap row opens or closes it, and a double-click on a code row edits it at
    /// Code zoom. Anywhere, ⌘-click goes to the definition.
    override func mouseDown(with event: NSEvent) {
        guard let model else { return super.mouseDown(with: event) }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let p = model.projection, let row = p.row(at: index) {
            if let id = row.id { model.toggle(id); return }
            if event.clickCount == 2, let source = model.sourceOffset(forDisplay: index) {
                model.showCode(at: source)
                return
            }
        }
        if event.modifierFlags.contains(.command), let source = model.sourceOffset(forDisplay: index) {
            Task { @MainActor in await model.definition(at: source) }
            return
        }
        super.mouseDown(with: event)
        keys?.leaveVisualByClick(in: self)
        syncMode()
        clampNormalCaret()
        // A drag across text selects whole lines, as V does, so the pill can offer to blur them as one piece.
        if event.clickCount == 1, selectedRange().length > 0 { keys?.selectDragged(from: index, in: self) }
    }

    /// Tells the model which vim mode the last key left (the blame is hidden outside normal mode).
    private func syncMode() {
        guard let mode = keys?.vim.mode, model?.vimMode != mode else { return }
        model?.vimMode = mode
        model?.intel.modeChanged(mode)
        setNeedsDisplay(visibleRect)
    }

    /// Marks the bracket next to the caret and its partner.
    func markBrackets() {
        guard let lm = layoutManager else { return }
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (string as NSString).length))
        guard selectedRange().length == 0, let (a, b) = EditActions.bracketPair(in: string, caret: selectedRange().location) else { return }
        for at in [a, b] { lm.addTemporaryAttribute(.backgroundColor, value: bracketColor, forCharacterRange: NSRange(location: at, length: 1)) }
    }
}

/// Line numbers, a red ● on lines with an error, a green ▶ on test functions. It draws itself: NSRulerView's own border
/// line is drawn outside the ruler in a SwiftUI host.
final class LineRuler: NSRulerView {
    private weak var textView: CodeTextView?
    private let model: WorkbenchModel
    private let width = Skin.gutterW

    init(textView: CodeTextView, model: WorkbenchModel) {
        self.textView = textView
        self.model = model
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = width
        clipsToBounds = true  // a line scrolled half out of view must not draw over the header (macOS 14 stopped clipping by default)
    }

    required init(coder: NSCoder) { fatalError("unused") }

    override var requiredThickness: CGFloat { width }
    override var isFlipped: Bool { true }

    /// One entry per line showing: its 0-based display line, y in ruler coordinates, and height.
    private func visibleLines() -> [(line: Int, y: CGFloat, height: CGFloat)] {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, let scroll = scrollView else { return [] }
        let visible = scroll.contentView.bounds
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        var out: [(Int, CGFloat, CGFloat)] = []
        var lastLine = -1
        lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphRange, _ in
            let location = lm.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil).location
            let line = TextLines.line(containing: location, starts: tv.lineStarts)
            guard line != lastLine, tv.lineStarts[line] == location else { return }  // a wrapped continuation has no number
            lastLine = line
            out.append((line, rect.minY + tv.textContainerOrigin.y - visible.minY, rect.height))
        }
        let extra = lm.extraLineFragmentRect
        if extra.height > 0, tv.lineStarts.count - 1 > lastLine {
            out.append((tv.lineStarts.count - 1, extra.minY + tv.textContainerOrigin.y - visible.minY, extra.height))
        }
        return out
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor(Skin.bg).setFill()
        bounds.fill()
        guard let tv = textView else { return }
        let caretLine = TextLines.line(containing: tv.selectedRange().location, starts: tv.lineStarts)
        let sources = model.projection == nil ? model.markSources : []
        // As the prototype: an 18 pt column for marks (the caret ▌, a test ▶, an error ●), the number right-aligned
        // in the next 34 pt, then 14 pt to the code. The caret line is tinted across the gutter too.
        for l in visibleLines() {
            guard let g = model.gutter(displayLine: l.line + 1) else { continue }
            let row = NSRect(x: 0, y: l.y, width: width, height: l.height)
            if let tint = sources.lazy.compactMap({ $0.tint(line: g.number - 1) }).first { NSColor(tint).setFill(); row.fill() }
            if l.line != caretLine, tv.visualLines?.contains(l.line) == true { tv.visualColor.setFill(); row.fill() }
            if l.line == caretLine, tv.selectedRange().length == 0 { NSColor(Skin.focusTint).setFill(); row.fill() }
            let label = NSAttributedString(string: "\(g.number)", attributes: CodeTextView.base.merging(
                [.foregroundColor: NSColor(Skin.faint).withAlphaComponent(g.summary ? 0.5 : 1)]) { _, new in new })
            label.draw(with: NSRect(x: 18, y: l.y, width: 34, height: l.height).offsetBy(dx: 34 - label.size().width, dy: 0),
                       options: .usesLineFragmentOrigin)
            let mark = { (s: String, c: Color) in
                let a = NSAttributedString(string: s, attributes: [.font: Skin.nsSans(10), .foregroundColor: NSColor(c)])
                a.draw(at: NSPoint(x: (18 - a.size().width) / 2, y: l.y + (l.height - a.size().height) / 2))
            }
            let marks = sources.flatMap { $0.gutter(line: g.number - 1) }
            let eye = marks.contains { if case .eye = $0.shape { true } else { false } }
            // One thing in the first column: a test's ▶, else a source's badge (a problem, the lightbulb), else the eye or
            // the caret's ▌. The pseudo view has no sources, so its errors keep their own ●.
            let first = marks.first { switch $0.shape { case .badge, .symbol: true; default: false } }
            if g.test != nil { mark("▶", Skin.green) }
            else if let first {
                switch first.shape {
                case .badge(let s): mark(s, first.color)
                case .symbol(let name): symbol(name, color: first.color, row: row)
                default: break
                }
            }
            else if g.error, sources.isEmpty { mark("●", Skin.red) }
            else if l.line == caretLine, !eye { mark("▌", Skin.blue) }
            for m in marks { draw(m, row: row, hidden: g.test != nil || first != nil) }
        }
    }

    /// A mark from a `MarkSource`, in the row's coordinates.
    private func draw(_ mark: GutterMark, row: NSRect, hidden: Bool) {
        NSColor(mark.color).setFill()
        switch mark.shape {
        case .eye(let blurred):
            // The first column is a test's ▶ or a problem's ● before it is an eye.
            guard !hidden else { return }
            symbol(blurred ? "eye.slash" : "eye", color: mark.color, row: row)
        case .badge, .symbol: break
        case .bar(let x, let w):
            NSRect(x: x, y: row.minY, width: w, height: row.height).fill()
        case .dot(let x, let d):
            NSBezierPath(ovalIn: NSRect(x: x, y: row.minY + (row.height - d) / 2, width: d, height: d)).fill()
        case .wedge(let x):
            // ▶ just above the line: its tip points at the lines that lost text.
            let p = NSBezierPath()
            p.move(to: NSPoint(x: x + 0.5, y: row.minY - 4))
            p.line(to: NSPoint(x: x + 0.5, y: row.minY + 2))
            p.line(to: NSPoint(x: x + 6, y: row.minY - 1))
            p.close()
            p.fill()
        }
    }

    /// An SF Symbol centred in the first column, filled with one colour (the glyph's shape filled with it).
    private func symbol(_ name: String, color: Color, row: NSRect) {
        let config = NSImage.SymbolConfiguration(pointSize: Tuning.Veil.eyeSize, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let tint = NSColor(color)
        let image = NSImage(size: symbol.size, flipped: false) { r in
            symbol.draw(in: r)
            tint.set()
            r.fill(using: .sourceIn)
            return true
        }
        image.draw(in: NSRect(x: (18 - image.size.width) / 2, y: row.minY + (row.height - image.size.height) / 2, width: image.size.width, height: image.size.height))
    }

    /// The line under a point of the ruler, when the point is on that line's wishlang mark: 9 pt wide beside the stripe, and
    /// only beside the eye when the line has one.
    private func wishLine(at p: NSPoint) -> Int? {
        guard model.wish.active, model.projection == nil,
              let hit = visibleLines().first(where: { p.y >= $0.y && p.y < $0.y + $0.height }) else { return nil }
        let eye = !model.veilState.all && model.veils.contains { $0.sig == hit.line }
        let from = eye ? CGFloat(Tuning.Wish.stripeX) : CGFloat(Tuning.Wish.hitFrom)
        return p.x >= from && p.x < CGFloat(Tuning.Wish.hitTo) ? hit.line : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { model.wishHover(line: wishLine(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { model.wishHover(line: nil) }

    /// Clicking a ▶ runs that unit test; clicking the eye on a block's first line blurs or shows it; clicking a wishlang mark
    /// pins its note.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let line = wishLine(at: p), model.wishTells(line) != nil { model.wishPin(line: line); return }
        guard let hit = visibleLines().first(where: { p.y >= $0.y && p.y < $0.y + $0.height }) else { return }
        if let name = model.gutter(displayLine: hit.line + 1)?.test {
            Task { @MainActor in await model.run(.unit, test: name) }
        } else if p.x < 18, model.projection == nil, !model.veilState.all, let v = model.veils.first(where: { $0.sig == hit.line }), model.gutter(displayLine: hit.line + 1)?.error != true {
            model.toggle(v)
        }
    }

    override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }
}
