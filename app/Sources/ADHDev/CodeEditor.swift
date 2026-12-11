import ADHDevCore
import AppKit
import SwiftUI

/// The editor: an NSTextView on TextKit 1 (the ruler and the bracket marks need a layout manager) inside a scroll view,
/// with a line-number gutter. All colours come from the skin.
struct CodeEditor: NSViewRepresentable {
    let model: WorkbenchModel
    let skin: Skin

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: NSViewRepresentableContext<CodeEditor>) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let tv = CodeTextView(usingTextLayoutManager: false)
        tv.model = model
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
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
        tv.textContainerInset = NSSize(width: 6, height: 8)
        scroll.documentView = tv

        let ruler = LineRuler(textView: tv, model: model)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.ruler = ruler
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { _ in ruler.needsDisplay = true }
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let o = coordinator.scrollObserver { NotificationCenter.default.removeObserver(o) }
    }

    func updateNSView(_ scroll: NSScrollView, context: NSViewRepresentableContext<CodeEditor>) {
        guard let tv = scroll.documentView as? CodeTextView, let storage = tv.textStorage else { return }
        tv.textColor = NSColor(skin.ink.ink)
        tv.insertionPointColor = NSColor(skin.ink.primary)
        tv.backgroundColor = NSColor(skin.ink.bg)
        tv.currentLineColor = NSColor(skin.ink.ink).withAlphaComponent(0.06)
        tv.bracketColor = NSColor(skin.ink.ink).withAlphaComponent(0.18)
        tv.selectedTextAttributes = [.backgroundColor: NSColor(skin.ink.primary).withAlphaComponent(0.3)]
        context.coordinator.ruler?.skin = skin

        let projection = model.projection
        tv.isEditable = projection == nil
        let display = projection?.text ?? model.text
        if tv.string != display {
            tv.string = display
            tv.undoManager?.removeAllActions()
            tv.setSelectedRange(NSRange(location: 0, length: 0))
        }
        tv.refreshLineStarts()
        if let projection { paint(projection, storage) } else { paint(storage) }
        tv.veilOverlay.onToggle = { v in MainActor.assumeIsolated { model.toggleVeil(sigLine: v.sig) } }
        tv.veilOverlay.update(veils: projection == nil ? model.veils : [], state: model.veilState, skin: skin)
        if let sel = model.pendingSelection, NSMaxRange(sel) <= storage.length {
            model.pendingSelection = nil
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(sel)
            tv.scrollRangeToVisible(sel)
            tv.showFindIndicator(for: NSRange(location: sel.location, length: min(1, storage.length - sel.location)))
        }
        context.coordinator.ruler?.needsDisplay = true
    }

    /// Token colours and diagnostic underlines, as attributes over the plain text.
    private func paint(_ storage: NSTextStorage) {
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: CodeTextView.font, .foregroundColor: NSColor(skin.ink.ink)], range: all)
        for t in model.tokens where NSMaxRange(t.range) <= storage.length {
            storage.addAttribute(.foregroundColor, value: NSColor(color(t.kind)), range: t.range)
        }
        let starts = model.lineStarts
        for d in model.diagnostics {
            let start = TextLines.offset(line: d.line, character: d.character, starts: starts, length: storage.length)
            var end = TextLines.offset(line: d.endLine, character: d.endCharacter, starts: starts, length: storage.length)
            if end <= start { end = min(start + 1, storage.length) }
            guard end > start else { continue }
            storage.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                   .underlineColor: NSColor(d.severity == 1 ? skin.ink.danger : skin.ink.warn),
                                   .toolTip: d.message], range: NSRange(location: start, length: end - start))
        }
        storage.endEditing()
    }

    /// Pseudo rows: summaries in a reading face with their marks muted, the file's own line in the primary colour,
    /// gap rows quiet, and code rows with their token colours.
    private func paint(_ p: Projection, _ storage: NSTextStorage) {
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: CodeTextView.font, .foregroundColor: NSColor(skin.ink.ink)], range: all)
        let starts = model.lineStarts, tokens = model.tokens
        let summaryFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        for row in p.rows where NSMaxRange(row.range) <= storage.length {
            switch row.kind {
            case .summary, .gap:
                let isGap: Bool = if case .gap = row.kind { true } else { false }
                let ink = isGap ? skin.ink.muted : row.depth == 0 ? skin.ink.primary : skin.ink.ink
                storage.addAttributes([.foregroundColor: NSColor(ink), .font: isGap ? CodeTextView.font : summaryFont], range: row.range)
                storage.addAttributes([.foregroundColor: NSColor(skin.ink.muted), .font: CodeTextView.font],
                                      range: NSRange(location: row.range.location, length: min(row.markLength, row.range.length)))
            case .code:
                storage.addAttribute(.foregroundColor, value: NSColor(skin.ink.ink).withAlphaComponent(0.75), range: row.range)
                guard row.line < starts.count else { continue }
                let src = NSRange(location: starts[row.line], length: row.range.length)
                // Tokens are sorted by start; the first that can touch this line, by binary search.
                var lo = 0, hi = tokens.count
                while lo < hi { let mid = (lo + hi) / 2; if NSMaxRange(tokens[mid].range) <= src.location { lo = mid + 1 } else { hi = mid } }
                var i = lo
                while i < tokens.count, tokens[i].range.location < NSMaxRange(src) {
                    let part = NSIntersectionRange(tokens[i].range, src)
                    if part.length > 0 {
                        storage.addAttribute(.foregroundColor, value: NSColor(color(tokens[i].kind)),
                                             range: NSRange(location: row.range.location + part.location - src.location, length: part.length))
                    }
                    i += 1
                }
            }
        }
        storage.endEditing()
    }

    private func color(_ kind: Syntax.TokenKind) -> Color {
        switch kind {
        case .keyword: skin.ink.xp
        case .function: skin.ink.warn
        case .type: skin.ink.primary
        case .string: skin.ink.good
        case .number: skin.ink.heat
        case .comment: skin.ink.muted
        case .macro, .attribute: skin.ink.hp
        case .lifetime: skin.ink.rest
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: WorkbenchModel
        weak var ruler: LineRuler?
        var scrollObserver: Any?
        init(model: WorkbenchModel) { self.model = model }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? CodeTextView, tv.isEditable else { return }
            tv.refreshLineStarts()
            MainActor.assumeIsolated { model.edited(tv.string) }
            ruler?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ n: Notification) {
            guard let tv = n.object as? CodeTextView else { return }
            MainActor.assumeIsolated { model.caretMoved(to: tv.selectedRange().location) }
            tv.markBrackets()
            tv.hidePill()
            tv.veilOverlay.layout()
            tv.needsDisplay = true
            ruler?.needsDisplay = true
        }
    }
}

final class CodeTextView: NSTextView {
    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    weak var model: WorkbenchModel?
    var currentLineColor = NSColor.clear
    var bracketColor = NSColor.clear
    /// UTF-16 offset of each line's start; the gutter reads it on every scroll.
    private(set) var lineStarts = [0]
    /// Vim layer state between keys (see `VimEditor.swift`): the column j/k keep, and the visual-line anchor and cursor.
    var vimGoal: Int?
    var vimAnchor = 0
    var vimCursor = 0
    /// Claude's summaries over blurred code.
    private(set) lazy var veilOverlay = VeilOverlay(textView: self)

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        veilOverlay.layout()
    }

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
        if selectedRange().length == 0, let r = caretLineRect() {
            currentLineColor.setFill()
            r.fill()
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
    }

    // MARK: Keys

    /// Vim's keys first; in insert mode every other key goes on to the text system untouched.
    override func keyDown(with event: NSEvent) {
        if let model, isEditable, vimHandles(event, model: model) { return }
        super.keyDown(with: event)
    }

    /// Normal and visual mode draw the caret as a block over the character.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard blockCaret else { return super.drawInsertionPoint(in: rect, color: color, turnedOn: flag) }
        super.drawInsertionPoint(in: blockRect(rect), color: color.withAlphaComponent(Tuning.Vim.caretOpacity), turnedOn: flag)
    }

    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(blockCaret ? blockRect(rect) : rect, avoidAdditionalLayout: flag)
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
        showPillIfDragged()
    }

    /// The 0-based lines the selection covers, nil for a caret or a selection inside one line. A selection ending at
    /// the start of a line leaves that line out.
    func selectedLines() -> ClosedRange<Int>? {
        let sel = selectedRange()
        guard sel.length > 0 else { return nil }
        let first = TextLines.line(containing: sel.location, starts: lineStarts)
        var last = TextLines.line(containing: NSMaxRange(sel), starts: lineStarts)
        if lineStarts[last] == NSMaxRange(sel) { last -= 1 }
        return last > first ? first...last : nil
    }

    private var pill: PiecePill?

    func hidePill() {
        pill?.removeFromSuperview()
        pill = nil
    }

    /// After a drag across lines, a "Blur as one" pill under the end of the selection.
    private func showPillIfDragged() {
        hidePill()
        guard let range = selectedLines(), let skin = veilOverlay.skin, let lm = layoutManager, let tc = textContainer else { return }
        let end = NSMaxRange(selectedRange())
        let glyph = lm.glyphIndexForCharacter(at: max(0, end - 1))
        let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let p = PiecePill(skin: skin) { [weak self] in
            self?.hidePill()
            guard let model = self?.model else { return }
            MainActor.assumeIsolated { model.perform(.blurAsOne(range)) }
        }
        let right = textContainerOrigin.x + tc.size.width - p.frame.width - 8
        p.frame.origin = NSPoint(x: max(8, min(right, textContainerOrigin.x + lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).maxX)), y: line.maxY + textContainerOrigin.y + 3)
        addSubview(p)
        pill = p
    }

    /// Right-click on a summarised block offers to blur it or show its code, above the standard items.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        let at = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let line = TextLines.line(containing: at, starts: lineStarts)
        var items: [NSMenuItem] = []
        if let v = veilOverlay.veils.at(line: line) {
            items.append(menuItem(veilOverlay.isBlurred(v) ? "Show the code" : "Blur as a summary", #selector(toggleVeilFromMenu(_:)), v.sig))
            if v.kind == .piece { items.append(menuItem("Remove this piece", #selector(removePieceFromMenu(_:)), line)) }
        }
        if let lines = selectedLines(), NSLocationInRange(at, selectedRange()) || at == NSMaxRange(selectedRange()) {
            items.append(menuItem("Blur selection as one piece", #selector(blurSelectionFromMenu(_:)), lines.lowerBound))
        }
        for (i, item) in items.enumerated() { menu?.insertItem(item, at: i) }
        if !items.isEmpty { menu?.insertItem(.separator(), at: items.count) }
        return menu
    }

    private func menuItem(_ title: String, _ action: Selector, _ value: Int) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.representedObject = value
        item.target = self
        return item
    }

    @objc private func toggleVeilFromMenu(_ item: NSMenuItem) {
        guard let sig = item.representedObject as? Int else { return }
        veilOverlay.onToggle?(Veil(sig: sig, from: sig, to: sig, summary: nil))
    }

    @objc private func removePieceFromMenu(_ item: NSMenuItem) {
        guard let line = item.representedObject as? Int, let model else { return }
        MainActor.assumeIsolated { model.removePiece(at: line) }
    }

    @objc private func blurSelectionFromMenu(_ item: NSMenuItem) {
        guard let range = selectedLines(), let model else { return }
        MainActor.assumeIsolated { model.perform(.blurAsOne(range)) }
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
    var skin: Skin? { didSet { needsDisplay = true } }
    private let width: CGFloat = 52

    init(textView: CodeTextView, model: WorkbenchModel) {
        self.textView = textView
        self.model = model
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = width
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
        guard let skin else { return }
        NSColor(skin.ink.bg).setFill()
        bounds.fill()
        guard let tv = textView else { return }
        let caretLine = TextLines.line(containing: tv.selectedRange().location, starts: tv.lineStarts)
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for l in visibleLines() {
            guard let g = model.gutter(displayLine: l.line + 1) else { continue }
            let ink = NSColor(l.line == caretLine ? skin.ink.ink : skin.ink.muted).withAlphaComponent(g.summary ? 0.5 : 1)
            let label = NSAttributedString(string: "\(g.number)", attributes: [.font: font, .foregroundColor: ink])
            let size = label.size()
            label.draw(at: NSPoint(x: width - 18 - size.width, y: l.y + (l.height - size.height) / 2))
            if let v = veil(onLine: l.line) {
                let name = tv.veilOverlay.state.isBlurred(v, caretLine: caretLine) ? "eye.slash" : "eye"
                let size = Tuning.Veil.eyeSize
                let tint = NSColor(skin.ink.primary).withAlphaComponent(name == "eye" ? 0.4 : 0.9)
                if let img = NSImage(systemSymbolName: name, accessibilityDescription: "Summary")?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: [tint]))) {
                    let w = img.size.width, h = img.size.height
                    img.draw(in: NSRect(x: Tuning.Veil.eyeLeft, y: l.y + (l.height - h) / 2, width: w, height: h))
                }
            }
            if g.test != nil {
                NSAttributedString(string: "▶", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor(skin.ink.good)])
                    .draw(at: NSPoint(x: width - 13, y: l.y + (l.height - 11) / 2))
            } else if g.error {
                NSColor(skin.ink.danger).setFill()
                NSBezierPath(ovalIn: NSRect(x: width - 12, y: l.y + l.height / 2 - 3, width: 6, height: 6)).fill()
            }
        }
    }

    /// The veil whose signature is on this 0-based line, with the editor showing source lines.
    private func veil(onLine line: Int) -> Veil? {
        guard model.projection == nil else { return nil }
        return textView?.veilOverlay.veils.first { $0.sig == line }
    }

    /// Clicking a ▶ runs that unit test; clicking the eye blurs the block or shows its code.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let y = p.y
        if p.x < 22, let tv = textView, let hit = visibleLines().first(where: { y >= $0.y && y < $0.y + $0.height }),
           let v = veil(onLine: hit.line) {
            tv.veilOverlay.onToggle?(v)
            return
        }
        guard let hit = visibleLines().first(where: { y >= $0.y && y < $0.y + $0.height }),
              let name = model.gutter(displayLine: hit.line + 1)?.test else { return }
        Task { @MainActor in await model.run(.unit, test: name) }
    }

    override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }
}
