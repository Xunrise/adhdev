import ADHDevCore
import AppKit
import Observation

/// The editor's key layer: vim's modes (`Vim`), and the one place where features bind their own keys. Normal and visual mode
/// keep every key to themselves; insert mode hands typing back to the text view.
///
/// Other stories bind in their screen's setup, once the thing they act on exists, and rebind when its state changes (a
/// binding replaces the one before it under the same keys):
///
///     keys.bind("␣h", "who wrote it") { tv in … }                       // leader: ␣h
///     keys.group("␣w", "wish view"); keys.bind("␣wa", "all code") { … }  // ␣w, then a
///     keys.bind("za", "unblur", hint: .init("za", "unblur", order: 10)) { … }
///     keys.bind("-", "files", hint: .init("-", "files", order: 85)) { … } // one key in normal mode
///     keys.bind("⌃o", "back") { … }
///
/// The action gets the text view: `visualLines` is the selection (call `finishVisual()` when the action used it),
/// `caretLine` the cursor, and `go(toLine:)` moves it. `unbind` takes a key away. Hints and which-key follow the bindings.
@MainActor @Observable
final class EditorKeys {
    typealias Action = @MainActor (CodeTextView) -> Void

    private(set) var vim = Vim()
    private(set) var map = KeyMap()
    @ObservationIgnored private var actions: [KeyMap.Spec: Action] = [:]
    /// What `:q`, `:q!`, `:wq` and `:x` do after the write or revert: close the file. The spots story sets it.
    @ObservationIgnored var closeFile: (@MainActor () -> Void)?
    /// What the open `ask` prompt does with its answer.
    @ObservationIgnored private var answer: (@MainActor (String) -> Void)?
    /// Bumped by every key, so a leader key's wait for the next one ends when one comes.
    @ObservationIgnored private var keyCount = 0
    /// The keys of a list or card over the editor while it has them, in place of the editor's own.
    var popupHints: [(String, String)]?

    // MARK: Binding

    func bind(_ keys: String, _ label: String, whichKey: KeyMap.WhichKey = .plain, hint: KeyMap.Hint? = nil,
              visualHint: KeyMap.Hint? = nil, action: @escaping Action) {
        guard let spec = KeyMap.Spec(keys) else { return }
        map.bind(keys, label: label, whichKey: whichKey, hint: hint, visualHint: visualHint)
        actions[spec] = action
        sync()
    }

    /// Names a leader prefix, for which-key.
    func group(_ keys: String, _ label: String) {
        map.group(keys, label: label)
        sync()
    }

    func unbind(_ keys: String) {
        guard let spec = KeyMap.Spec(keys) else { return }
        map.unbind(keys)
        actions[spec] = nil
        sync()
    }

    private func sync() {
        vim.leader = map.leader
        vim.pairs = map.pairs
    }

    /// A fresh editor: normal mode, nothing pending.
    func reset() {
        vim = Vim(leader: map.leader)
        vim.pairs = map.pairs
    }

    /// A notice on the hint bar, until the next key.
    func say(_ text: String) { vim.message = text }

    /// A question on the hint bar's command line, prefilled (rename's `rename: name`); ↵ hands the answer to `then`.
    func ask(_ label: String, prefill: String, then: @escaping @MainActor (String) -> Void) {
        answer = then
        vim.ask(label, text: prefill)
    }

    /// A ⌘ key bound with `bind("⌘t", …)`; false when nothing is bound to it.
    func command(_ c: Character, in tv: CodeTextView) -> Bool {
        guard let action = actions[.command(c)] else { return false }
        action(tv)
        return true
    }

    /// An action that used the selection ends visual mode.
    func finishVisual() { vim.finishVisual() }

    /// A click leaves visual line mode, as it does in vim.
    func leaveVisualByClick(in tv: CodeTextView) {
        guard vim.mode == .visualLine else { return }
        _ = vim.handle(.escape)
        tv.visualAnchor = nil
        tv.redraw()
    }

    /// A mouse drag across text selects whole lines, as V does (the pill and zf then work on it). The drag began on the
    /// line at `start` (a character offset); the caret goes to the line it ended on. Inside insert mode a drag stays text.
    func selectDragged(from start: Int, in tv: CodeTextView) {
        guard vim.mode == .normal else { return }
        let sel = tv.selectedRange()
        let (anchor, caret) = TextLines.dragged(selection: sel.location..<NSMaxRange(sel), from: start, starts: tv.lineStarts)
        _ = vim.handle(.char("V"))
        tv.visualAnchor = anchor
        tv.go(toLine: caret)
    }

    // MARK: The hint bar

    var status: String? { vim.mode == .insert ? "-- INSERT --" : vim.mode == .visualLine ? "-- VISUAL LINE --" : nil }
    var prompt: String? { vim.prompt?.line }
    var message: String? { vim.message }
    /// The count or prefix typed so far; `␣` alone shows as the which-key lead instead.
    var pending: String { vim.pending }

    var hints: [(String, String)] {
        if vim.prompt != nil { return [] }
        if let path = vim.leaderPath { return map.whichKey(after: path).map { ($0.key, $0.label) } }
        if let popupHints { return popupHints }
        switch vim.mode {
        case .insert: return [("type", "edit"), ("⌫", "delete"), ("↵", "new line"), ("⌃n ⌃␣", "complete"), ("Esc ⌃[", "normal mode")]
        case .visualLine: return map.hints(visual: true).map { ($0.key, $0.label) }
        case .normal: return map.hints(visual: false).map { ($0.key, $0.label) }
        }
    }

    // MARK: Keys

    /// True when the editor used the key up; false hands it to the text view (typing in insert mode).
    func handle(_ e: NSEvent, in tv: CodeTextView) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let inserting = vim.mode == .insert
        if flags.contains(.command) { return false }
        if flags.contains(.option) { return !inserting }
        let idle = vim.pending.isEmpty && vim.prompt == nil
        guard let key = Self.key(e, control: flags.contains(.control), arrows: idle && !inserting) else { return !inserting }
        if !inserting, idle, let action = actions[Self.spec(of: key)] {
            action(tv)
            return true
        }
        keyCount += 1
        let out = vim.handle(key)
        guard out.consumed else { return false }
        for c in out.commands { run(c, in: tv) }
        if vim.leaderWaiting { runAfterWait(in: tv) }
        return true
    }

    /// A bound leader key that also starts longer ones (␣r, ␣rn) runs when no key follows it in time.
    private func runAfterWait(in tv: CodeTextView) {
        let count = keyCount
        Task { [weak self, weak tv] in
            try? await Task.sleep(for: .seconds(Tuning.Vim.leaderTimeout))
            guard let self, let tv, keyCount == count else { return }
            for c in vim.leaderTimedOut().commands { run(c, in: tv) }
        }
    }

    private static func spec(of key: Vim.Key) -> KeyMap.Spec {
        switch key {
        case .ctrl(let c): .ctrl(c)
        case .char(let c): .normal(c)
        default: .leader([])
        }
    }

    /// Arrows stand for hjkl while nothing is pending.
    private static func key(_ e: NSEvent, control: Bool, arrows: Bool) -> Vim.Key? {
        switch e.keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 51: return .backspace
        case 123: return arrows ? .char("h") : nil
        case 124: return arrows ? .char("l") : nil
        case 125: return arrows ? .char("j") : nil
        case 126: return arrows ? .char("k") : nil
        default: break
        }
        // A control chord's own characters are control codes: ask for the key without them.
        guard let c = (control ? e.charactersIgnoringModifiers : e.characters)?.first,
              c.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 0xF700 }) else { return nil }
        return control ? .ctrl(c) : .char(c)
    }

    private func run(_ c: Vim.Command, in tv: CodeTextView) {
        switch c {
        case .leader(let path): actions[.leader(path)]?(tv)
        case .pair(let a, let b): actions[.pair(a, b)]?(tv)
        case .ex(let ex): tv.perform(ex, keys: self)
        case .answer(let text):
            let then = answer
            answer = nil
            then?(text)
        default: tv.perform(c, keys: self)
        }
    }
}
