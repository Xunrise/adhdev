import ADHDevCore
import AppKit

/// The editor end of the vim layer: key events become `Vim.Key`s, the machine's commands become caret moves,
/// scrolls and edits on the text view. All the rules live in `Vim` and `VimMotion`; this only applies them.
extension CodeTextView {
    private static let charWidth = NSString("M").size(withAttributes: [.font: font]).width

    var blockCaret: Bool { isEditable && model?.vim.mode != .insert }

    func blockRect(_ rect: NSRect) -> NSRect {
        var r = rect
        r.size.width = max(r.width, Self.charWidth)
        return r
    }

    // MARK: Keys

    /// True when vim used the key up. Command-keys are never vim's (menus and ⌘/ ⌘F stay), and in normal mode a key
    /// without a meaning is swallowed so it cannot type, except the arrows and function keys, which move the caret.
    func vimHandles(_ event: NSEvent, model: WorkbenchModel) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        guard !flags.contains(.command) else { return false }
        guard let key = Self.vimKey(event, control: flags.contains(.control)) else {
            let navigation = event.characters?.unicodeScalars.first.map { (0xF700...0xF8FF).contains($0.value) } ?? false
            return model.vim.mode != .insert && !navigation
        }
        let out = model.vim.handle(key)
        guard out.consumed else { return false }
        perform(out.commands, model: model)
        needsDisplay = true
        updateInsertionPointStateAndRestartTimer(true)
        return true
    }

    static func vimKey(_ e: NSEvent, control: Bool) -> Vim.Key? {
        switch e.keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 51: return .backspace
        default: break
        }
        guard let chars = e.charactersIgnoringModifiers, chars.count == 1, let c = chars.first,
              !(c.unicodeScalars.first.map { (0xF700...0xF8FF).contains($0.value) } ?? false) else { return nil }
        return control ? .ctrl(Character(c.lowercased())) : .char(c)
    }

    // MARK: Commands

    private var ns: NSString { string as NSString }

    /// Where the motions start: the caret, or in visual-line mode the moving end of the selection.
    private func cursor(_ model: WorkbenchModel) -> Int { model.vim.mode == .visualLine ? vimCursor : selectedRange().location }

    private func place(_ offset: Int, _ model: WorkbenchModel, reveal: Bool = true) {
        if model.vim.mode == .visualLine {
            vimCursor = offset
            selectVisualLines()
        } else {
            setSelectedRange(NSRange(location: offset, length: 0))
        }
        if reveal { revealLine(of: offset) }
    }

    /// Scrolls as vim does: not at all when the line shows, to the nearest edge when it is just off, centred when far.
    private func revealLine(of offset: Int) {
        guard let lm = layoutManager, let clip = enclosingScrollView?.contentView, ns.length > 0 else { return }
        var rect: NSRect
        if offset >= ns.length, lm.extraLineFragmentRect.height > 0 {
            rect = lm.extraLineFragmentRect
        } else {
            rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: min(offset, ns.length - 1)), effectiveRange: nil)
        }
        rect.origin.y += textContainerOrigin.y
        let view = clip.bounds
        let above = view.minY - rect.minY, below = rect.maxY - view.maxY
        var y: CGFloat
        if above > 0 { y = above > view.height / 2 ? rect.midY - view.height / 2 : rect.minY }
        else if below > 0 { y = below > view.height / 2 ? rect.midY - view.height / 2 : rect.maxY - view.height }
        else { return }
        y = min(max(y, 0), max(frame.height - view.height, 0))
        clip.scroll(to: NSPoint(x: view.origin.x, y: y))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    private func selectVisualLines() {
        let a = ns.lineRange(for: NSRange(location: min(vimAnchor, vimCursor), length: 0))
        let b = ns.lineRange(for: NSRange(location: max(vimAnchor, vimCursor), length: 0))
        setSelectedRange(NSUnionRange(a, b))
    }

    private var lineHeight: CGFloat { layoutManager?.defaultLineHeight(for: Self.font) ?? 16 }

    private func perform(_ commands: [Vim.Command], model: WorkbenchModel) {
        for command in commands {
            switch command {
            case .move(let motion, let count):
                let r = VimMotion.apply(motion, count: count, in: string, from: cursor(model), goal: vimGoal)
                vimGoal = r.goal
                place(r.offset, model)
            case .scroll(let kind, let count): scrollLines(VimMotion.scrollLines(kind, rows: Int((visibleRect.height / lineHeight).rounded(.down)), count: count), model)
            case .screen(let at): place(offsetOfScreenLine(at), model, reveal: false)
            case .align(let a): align(a, line: cursor(model))
            case .search(let pattern, let forward):
                if let hit = VimMotion.search(pattern, in: string, from: cursor(model), forward: forward) {
                    place(hit, model)
                } else {
                    model.vim.message = "E486: Pattern not found: \(pattern)"
                }
            case .insert(let at): insert(at)
            case .leaveInsert:
                setSelectedRange(NSRange(location: VimMotion.apply(.left, count: 1, in: string, from: selectedRange().location).offset, length: 0))
            case .enterVisualLine:
                vimAnchor = selectedRange().location
                vimCursor = vimAnchor
                selectVisualLines()
            case .leaveVisual:
                setSelectedRange(NSRange(location: vimCursor, length: 0))
            case .yankLines(let n):
                var range = ns.lineRange(for: NSRange(location: selectedRange().location, length: 0))
                for _ in 1..<max(n, 1) where NSMaxRange(range) < ns.length {
                    range = NSUnionRange(range, ns.lineRange(for: NSRange(location: NSMaxRange(range), length: 0)))
                }
                yank(range, model)
            case .yankSelection: yank(selectedRange(), model)
            case .veil(let c): model.perform(c)
            case .blurSelection:
                let sel = selectedRange()
                let first = TextLines.line(containing: sel.location, starts: lineStarts)
                let last = TextLines.line(containing: max(sel.location, NSMaxRange(sel) - 1), starts: lineStarts)
                model.perform(.blurAsOne(first...max(first, last)))
            case .ex(let ex): run(ex, model)
            case .leader(let path): if path == ["w"] { model.save() }
            }
            switch command {
            case .move, .scroll: break
            default: vimGoal = nil
            }
        }
    }

    // MARK: Scrolling

    /// ⌃d ⌃u ⌃f ⌃b: the caret and the view both move by `lines`.
    private func scrollLines(_ lines: Int, _ model: WorkbenchModel) {
        let r = VimMotion.apply(lines > 0 ? .down : .up, count: abs(lines), in: string, from: cursor(model), goal: vimGoal)
        vimGoal = r.goal
        if let clip = enclosingScrollView?.contentView {
            let top = min(max(clip.bounds.origin.y + CGFloat(lines) * lineHeight, 0), max(frame.height - clip.bounds.height, 0))
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        place(r.offset, model)
    }

    /// The first non-blank of the top, middle or bottom line showing.
    private func offsetOfScreenLine(_ at: Vim.ScreenLine) -> Int {
        let v = visibleRect
        let y = switch at { case .top: v.minY + lineHeight / 2; case .middle: v.midY; case .bottom: v.maxY - lineHeight * 0.9 }
        let index = characterIndexForInsertion(at: NSPoint(x: textContainerOrigin.x + 1, y: y))
        return VimMotion.apply(.firstNonBlank, count: 1, in: string, from: min(index, ns.length)).offset
    }

    /// zt zz zb: the line holding `offset` at the top, middle or bottom of the view.
    private func align(_ a: Vim.Align, line offset: Int) {
        guard let lm = layoutManager, let clip = enclosingScrollView?.contentView else { return }
        let glyph = lm.glyphIndexForCharacter(at: min(offset, max(ns.length - 1, 0)))
        let rect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = rect.minY + textContainerOrigin.y
        let target = switch a {
        case .top: y
        case .center: y + rect.height / 2 - clip.bounds.height / 2
        case .bottom: y + rect.height - clip.bounds.height
        }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(target, 0), max(frame.height - clip.bounds.height, 0))))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    // MARK: Insert

    private func insert(_ at: Vim.InsertAt) {
        let caret = selectedRange().location
        var start = 0, end = 0, contents = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: caret, length: 0))
        switch at {
        case .before: break
        case .after:
            if caret < contents { setSelectedRange(NSRange(location: NSMaxRange(ns.rangeOfComposedCharacterSequence(at: caret)), length: 0)) }
        case .lineStart: setSelectedRange(NSRange(location: VimMotion.apply(.firstNonBlank, count: 1, in: string, from: caret).offset, length: 0))
        case .lineEnd: setSelectedRange(NSRange(location: contents, length: 0))
        case .below:
            setSelectedRange(NSRange(location: contents, length: 0))
            insertNewline(nil)
        case .above:
            let lead = ns.substring(with: NSRange(location: start, length: contents - start)).prefix { $0 == " " || $0 == "\t" }
            insertText(lead + "\n", replacementRange: NSRange(location: start, length: 0))
            setSelectedRange(NSRange(location: start + lead.utf16.count, length: 0))
        }
    }

    // MARK: Yank and ex

    private func yank(_ range: NSRange, _ model: WorkbenchModel) {
        var text = ns.substring(with: range)
        if !text.hasSuffix("\n") { text += "\n" }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let n = text.filter { $0 == "\n" }.count
        model.vim.message = "\(n) line\(n == 1 ? "" : "s") yanked"
    }

    private func run(_ ex: Vim.Ex, _ model: WorkbenchModel) {
        switch ex {
        case .write, .writeAll, .writeQuit, .exit:
            model.save()
            if model.dirty { return }
            if ex == .write || ex == .writeAll { model.vim.message = "\"\(model.openPath)\" written" } else { model.onQuit?() }
        case .quit:
            if model.dirty { model.vim.message = "E37: No write since last change (add ! to override)" } else { model.onQuit?() }
        case .quitForce: model.onQuit?()
        case .reload: model.revert()
        case .line, .unknown: break
        }
    }
}
