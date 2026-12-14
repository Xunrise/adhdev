import ADHDevCore
import AppKit

/// The tree's keys, read before the editor sees them while the tree has the keys: j k and the arrows move and preview,
/// h l and - fold and open, ↵ keeps, s S the symbols, za zo zc folds, p P trim to the relevant files, / filters,
/// gg G the ends, Esc back to the file, q closes. Every other key is swallowed so it never types into the editor.
@MainActor
enum TreeKeys {
    private static var monitor: Any?

    static let hints: [(String, String)] = [
        ("j k", "preview"), ("h l", "fold, open"), ("↵", "open"), ("s S", "symbols"), ("za", "fold"),
        ("p P", "relevant only: folder, all"), ("/", "filter"), ("gg G", "top, bottom"), ("Esc", "back to your file"), ("q", "close"),
    ]

    static func install(workspace: WorkspaceStore, nav: Navigator) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in
            MainActor.assumeIsolated { handle(e, workspace: workspace, nav: nav) } ? nil : e
        }
    }

    /// True when the key was used up.
    private static func handle(_ e: NSEvent, workspace ws: WorkspaceStore, nav: Navigator) -> Bool {
        guard let tree = ws.activeTree, tree.focused, ws.mode != .plan else { return false }
        if e.type == .leftMouseDown {
            // A click into the code takes the keys back, and keeps a previewed file; a click in the tree is its own view's.
            if e.window?.contentView?.hitTest(e.locationInWindow).map(isEditor) == true {
                if tree.browser.preview != nil { tree.adoptPreview() } else { tree.leave() }
            }
            return false
        }
        let flags = e.modifierFlags.intersection([.command, .option, .control])
        guard let w = e.window, w.attachedSheet == nil, ws.switcher == nil, !nav.picking, !nav.composing, !nav.managing,
              flags.isDisjoint(with: [.command, .option]) else { return false }
        if let r = w.firstResponder as? NSTextView, !(r is CodeTextView) { return false }
        if w.typingInWeb { return false }
        if tree.prompt != nil { prompt(tree, e); return true }
        let ch = e.charactersIgnoringModifiers ?? ""
        let ctrl = flags == .control
        // Other ⌃ chords (⌃Tab for the spots) belong to their own monitors.
        if ctrl, ch != "d", ch != "u" { return false }
        let prefix = tree.pending
        tree.pending = ""
        if prefix == "z" {
            switch ch {
            case "a": tree.browser.fold(.toggle, in: tree.layout)
            case "o": tree.browser.fold(.open, in: tree.layout)
            case "c": tree.browser.fold(.close, in: tree.layout)
            default: break
            }
            return true
        }
        switch (e.keyCode, ch) {
        case (53, _):
            if tree.filter.isEmpty { tree.leave() } else { tree.cancelPrompt() }
        case (125, _), (_, "j"): tree.move(1)
        case (126, _), (_, "k"): tree.move(-1)
        case (_, "d") where ctrl: tree.move(12)
        case (_, "u") where ctrl: tree.move(-12)
        case (123, _), (_, "h"), (_, "-"): tree.left()
        case (124, _), (_, "l"): tree.right()
        case (36, _), (76, _), (_, "o"): tree.enter()
        case (_, "s"): tree.toggleSymbolsOfRow()
        case (_, "S"): tree.browser.toggleSymbolsAll()
        case (_, "p"): tree.browser.toggleTrim(in: tree.layout)
        case (_, "P"): tree.trimAll()
        case (_, "z"): tree.pending = "z"
        case (_, "g") where prefix == "g": tree.jump(to: 0)
        case (_, "g"): tree.pending = "g"
        case (_, "G"): tree.jump(to: tree.layout.rows.count - 1)
        case (_, "/"): tree.setPrompt("")
        case (_, "q"): tree.close(in: ws.mode)
        default: break
        }
        return true
    }

    /// The text after `/`: it filters as you type; ↵ keeps the filter, Esc drops it.
    private static func prompt(_ tree: TreeModel, _ e: NSEvent) {
        let text = tree.prompt ?? ""
        switch e.keyCode {
        case 53: tree.cancelPrompt()
        case 36, 76: tree.acceptPrompt()
        case 51: if text.isEmpty { tree.cancelPrompt() } else { tree.setPrompt(String(text.dropLast())) }
        default:
            guard let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 0xF700 }) else { return }
            tree.setPrompt(text + c)
        }
    }

    private static func isEditor(_ view: NSView) -> Bool {
        var v: NSView? = view
        while let x = v { if x is CodeTextView { return true }; v = x.superview }
        return false
    }
}
