import ADHDevCore
import AppKit

/// What the editor does with vim's commands: moving the caret and the view, the block caret, visual line mode, insert entry
/// and the ex commands. Motions are resolved by `VimMotion`; this only applies them.
extension CodeTextView {
    var caretOffset: Int { min(selectedRange().location, (string as NSString).length) }
    var caretLine: Int { TextLines.line(containing: caretOffset, starts: lineStarts) }
    private var lastLine: Int { lineStarts.count - 1 }

    /// The lines of the visual selection, nil outside visual mode.
    var visualLines: ClosedRange<Int>? { visualAnchor.map { min($0, caretLine)...max($0, caretLine) } }

    /// An action that used the selection (zf, m) ends visual mode.
    func finishVisual() {
        keys?.finishVisual()
        visualAnchor = nil
        redraw()
    }

    /// Puts the caret at an offset and brings it into view (a jump to the next problem).
    func place(caret offset: Int) { moveCaret(to: min(max(0, offset), (string as NSString).length)) }

    /// Replaces text through the undo stack as one change (an edit from the language server); the caret goes to
    /// `caret`, or stays on the text it was on.
    func apply(_ edits: [LSP.TextEdit], caret: Int? = nil) {
        guard let splice = LSP.splice(edits, in: string) else { return }
        let old = caretOffset
        let r = NSRange(location: splice.range.lowerBound, length: splice.range.count)
        guard shouldChangeText(in: r, replacementString: splice.text) else { return }
        replaceCharacters(in: r, with: splice.text)
        didChangeText()
        setSelectedRange(NSRange(location: min(caret ?? LSP.map(old, through: [splice]), (string as NSString).length), length: 0))
        followCaret()
        redraw()
    }

    /// Puts the caret on a 0-based line, as `:n` does, and brings it into view.
    func go(toLine line: Int) {
        let n = min(max(line, 0), lastLine)
        moveCaret(to: firstNonBlank(line: n))
    }

    // MARK: Rows

    private var rowHeight: CGFloat { Skin.codeLineH }
    private var clip: NSClipView? { enclosingScrollView?.contentView }
    private var topRow: Int { Int(((clip?.bounds.origin.y ?? 0) / rowHeight).rounded()) }
    private var visibleRows: Int { max(1, Int((clip?.bounds.height ?? rowHeight) / rowHeight)) }

    private func scroll(toY y: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        // x stays: the gutter is a content inset, so the leftmost scroll position is not 0.
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, y), max(0, frame.height - clip.bounds.height))))
        scroll.reflectScrolledClipView(clip)
    }

    /// After a move: when the caret line is outside the view, scroll so it sits a third of the way down.
    private func followCaret() {
        let top = topRow, rows = visibleRows, line = caretLine
        if line < top || line >= top + rows - 1 { scroll(toY: CGFloat(max(0, line - rows / 3)) * rowHeight) }
    }

    private func firstNonBlank(line: Int) -> Int {
        VimMotion.apply(.line(line + 1), count: 1, in: string, from: 0).offset
    }

    /// The rect of a line's row, in view coordinates: every row is one `codeLineH` high.
    func rowRect(line: Int) -> NSRect {
        NSRect(x: 0, y: textContainerOrigin.y + CGFloat(line) * rowHeight, width: bounds.width, height: rowHeight)
    }

    // MARK: Caret

    private func moveCaret(to offset: Int, goal: Int? = nil) {
        setSelectedRange(NSRange(location: offset, length: 0))
        goalColumn = goal
        followCaret()
        redraw()
    }

    /// Redraws the text, and the gutter beside it, which tints the caret and selected rows.
    func redraw() {
        // Only what shows: marking the whole view dirty lays out the whole text.
        setNeedsDisplay(visibleRect)
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        veilOverlay.showPill(lines: model?.projection == nil ? visualLines : nil) { [weak self] in self?.blurSelection() }
        veilOverlay.showCaret(keys == nil ? nil : caretRect(), line: caretLine, color: keys?.vim.mode == .insert ? caretBar : caretBlock)
        intelOverlay.place()
    }

    /// Normal mode never rests the caret past a line's last character, which a click can do.
    func clampNormalCaret() {
        guard keys?.vim.mode == .normal, selectedRange().length == 0 else { return }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: caretOffset, length: 0))
        let end = line.location + (ns.substring(with: line).hasSuffix("\n") ? line.length - 1 : line.length)
        if caretOffset == end, end > line.location { setSelectedRange(NSRange(location: ns.rangeOfComposedCharacterSequence(at: end - 1).location, length: 0)) }
    }

    /// The caret's rect in view coordinates: a block on the character in normal mode, a bar between characters in insert.
    func caretRect() -> NSRect? {
        guard let lm = layoutManager else { return nil }
        let ns = string as NSString
        let at = caretOffset
        let row = rowRect(line: caretLine)
        var x: CGFloat = textContainerOrigin.x
        if at < ns.length {
            let g = lm.glyphIndexForCharacter(at: at)
            x += lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + lm.location(forGlyphAt: g).x
        } else if at > 0, ns.character(at: at - 1) != 10 {
            x += lm.boundingRect(forGlyphRange: NSRange(location: lm.numberOfGlyphs - 1, length: 1), in: textContainer!).maxX
        }
        let bar = keys?.vim.mode == .insert
        let width = bar ? 2 : Skin.codeCharW
        // A line cut with … has nothing to show the caret on past the cut.
        x = min(x, max(0, bounds.width - width))
        return NSRect(x: x, y: row.minY + (rowHeight - 16) / 2, width: width, height: 16)
    }

    /// The caret is drawn here, not by the text view, so it is a block in normal mode and always shows, as in the design.
    func drawCaret() {
        guard keys != nil, let r = caretRect() else { return }
        (keys?.vim.mode == .insert ? caretBar : caretBlock).setFill()
        r.fill()
    }

    // MARK: Commands

    func perform(_ c: Vim.Command, keys: EditorKeys) {
        switch c {
        case .move(let m, let n):
            let r = VimMotion.apply(m, count: n, in: string, from: caretOffset, goal: goalColumn, stops: model?.wishStops)
            moveCaret(to: r.offset, goal: r.goal)
        case .scroll(let kind, let n):
            // The caret moves by the lines, and the view follows it.
            let lines = VimMotion.scrollLines(kind, rows: visibleRows, count: n)
            let r = VimMotion.apply(lines > 0 ? .down : .up, count: abs(lines), in: string, from: caretOffset, goal: goalColumn)
            moveCaret(to: r.offset, goal: r.goal)
        case .screen(let s):
            let f: Double = switch s { case .top: 0; case .middle: 0.5; case .bottom: 1 }
            go(toLineKeepingView: topRow + Int(Double(visibleRows - 2) * f))
        case .align(let a):
            let f: Double = switch a { case .top: 0; case .center: 0.5; case .bottom: 1 }
            scroll(toY: max(0, CGFloat(caretLine) - CGFloat(visibleRows - 1) * CGFloat(f)) * rowHeight)
        case .search(let pattern, let forward):
            if let hit = VimMotion.search(pattern, in: string, from: caretOffset, forward: forward) { moveCaret(to: hit) }
            else { keys.say("E486: Pattern not found: \(pattern)") }
        case .insert(let at): enterInsert(at)
        case .leaveInsert:
            let ns = string as NSString
            if caretOffset > ns.lineRange(for: NSRange(location: caretOffset, length: 0)).location {
                moveCaret(to: ns.rangeOfComposedCharacterSequence(at: caretOffset - 1).location)
            }
            redraw()
        case .enterVisualLine:
            visualAnchor = caretLine
            redraw()
        case .leaveVisual:
            visualAnchor = nil
            redraw()
        case .yankLines(let n): copy(lines: caretLine...min(caretLine + max(n, 1) - 1, lastLine))
        case .yankSelection: if let r = visualLines { copy(lines: r) }
        case .ex, .leader, .pair, .answer: break
        }
    }

    /// H M L: the caret to a line of the view, which stays where it is.
    private func go(toLineKeepingView line: Int) {
        let n = min(max(line, 0), lastLine)
        setSelectedRange(NSRange(location: firstNonBlank(line: n), length: 0))
        goalColumn = nil
        redraw()
    }

    private func copy(lines r: ClosedRange<Int>) {
        let ns = string as NSString
        let from = lineStarts[min(r.lowerBound, lastLine)]
        let to = r.upperBound + 1 < lineStarts.count ? lineStarts[r.upperBound + 1] : ns.length
        var text = ns.substring(with: NSRange(location: from, length: max(0, to - from)))
        if !text.hasSuffix("\n") { text += "\n" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func enterInsert(_ at: Vim.InsertAt) {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: caretOffset, length: 0))
        let content = ns.substring(with: line).hasSuffix("\n") ? line.length - 1 : line.length
        let end = line.location + content
        let indent = String(ns.substring(with: NSRange(location: line.location, length: content)).prefix { $0 == " " || $0 == "\t" })
        switch at {
        case .before: break
        case .after: if caretOffset < end { setSelectedRange(NSRange(location: NSMaxRange(ns.rangeOfComposedCharacterSequence(at: caretOffset)), length: 0)) }
        case .lineStart: setSelectedRange(NSRange(location: line.location + indent.utf16.count, length: 0))
        case .lineEnd: setSelectedRange(NSRange(location: end, length: 0))
        case .below:
            insertText("\n" + indent, replacementRange: NSRange(location: end, length: 0))
            // Inserting at another place than the caret leaves the caret where it was.
            setSelectedRange(NSRange(location: end + 1 + indent.utf16.count, length: 0))
        case .above:
            insertText(indent + "\n", replacementRange: NSRange(location: line.location, length: 0))
            setSelectedRange(NSRange(location: line.location + indent.utf16.count, length: 0))
        }
        goalColumn = nil
        followCaret()
        redraw()
    }

    // MARK: Ex

    func perform(_ ex: Vim.Ex, keys: EditorKeys) {
        guard let model else { return }
        let name = (model.openPath as NSString).lastPathComponent
        switch ex {
        case .write, .writeAll:
            let wrote = model.dirty
            model.save()
            keys.say(ex == .writeAll && !wrote ? "Nothing to write" : ex == .writeAll ? "1 file written" : "\"\(name)\" \(model.lines.count)L written")
        case .quit:
            if model.dirty { keys.say("E37: No write since last change (add ! to override)") } else { keys.closeFile?() }
        case .quitForce:
            model.revert()
            keys.closeFile?()
        case .writeQuit, .exit:
            model.save()
            if !model.dirty { keys.closeFile?() }
        case .reload:
            model.revert()
            keys.say("\"\(name)\" reverted")
        case .line, .unknown: break
        }
    }
}
