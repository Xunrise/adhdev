import ADHDevCore
import AppKit
import SwiftUI

// Editing the pseudocode: ze changes one step in a field, zE all of a function's steps in a box. The changed lines go to
// Claude, which rewrites the whole function; the rewrite shows as a diff under it and ⏎ puts it in the buffer.

/// A rewrite Claude returned, waiting for ⏎ or esc.
struct PendingRewrite {
    /// The item's tree id (`s0.i1`).
    let item: String
    /// The 0-based lines the item covered when the rewrite was asked for.
    let lines: ClosedRange<Int>
    let code: [String]
    let steps: [PseudoStep]
    let diff: [LineDiff.Row]
}

/// What the review panel shows: a header, the diff, and the 0-based line it sits under.
struct RewritePanelData {
    let header: String
    let rows: [LineDiff.Row]
    let below: Int
}

extension WorkbenchModel {
    func clearRewrite() {
        pendingRewrite = nil
        editedSteps = [:]
        stepStatus = [:]
    }

    /// `s0.i1.t2` as indexes: section, item, step.
    private func indexes(_ id: String) -> [Int] { id.split(separator: ".").map { Int($0.dropFirst()) ?? -1 } }

    func item(_ id: String) -> PseudoNode? {
        let p = indexes(id)
        guard let t = pseudo, p.count >= 2, t.nodes.indices.contains(p[0]), t.nodes[p[0]].children.indices.contains(p[1]) else { return nil }
        return t.nodes[p[0]].children[p[1]]
    }

    /// The step whose lines hold the 1-based `line` (`s0.i1.t2`), and its first line.
    func step(at line: Int) -> (id: String, start: Int)? {
        guard let t = pseudo else { return nil }
        for (si, s) in t.nodes.enumerated() where s.start <= line && line <= s.end {
            for (ii, it) in s.children.enumerated() where it.start <= line && line <= it.end {
                guard let ti = it.children.firstIndex(where: { $0.start <= line && line <= $0.end }) else { return nil }
                return ("s\(si).i\(ii).t\(ti)", it.children[ti].start)
            }
        }
        return nil
    }

    /// The item whose lines hold the 1-based `line`.
    func itemId(at line: Int) -> String? {
        guard let t = pseudo else { return nil }
        for (si, s) in t.nodes.enumerated() where s.start <= line && line <= s.end {
            if let ii = s.children.firstIndex(where: { $0.start <= line && line <= $0.end }) { return "s\(si).i\(ii)" }
        }
        return nil
    }

    func stepText(_ id: String) -> String? {
        let p = indexes(id)
        guard p.count == 3, let it = item("s\(p[0]).i\(p[1])"), it.children.indices.contains(p[2]) else { return nil }
        return editedSteps[id] ?? it.children[p[2]].summary
    }

    /// The item's steps as editable text: one per line, outcomes indented two spaces.
    func itemPseudo(_ itemId: String) -> String? {
        guard let it = item(itemId), !it.children.isEmpty else { return nil }
        return it.children.enumerated().map { i, s in String(repeating: "  ", count: s.depth ?? 0) + (editedSteps["\(itemId).t\(i)"] ?? s.summary) }.joined(separator: "\n")
    }

    /// The reader changed step `id` to `text`: Claude rewrites the item's code to match.
    func rewriteStep(_ id: String, to text: String) {
        let p = indexes(id)
        guard p.count == 3, let it = item("s\(p[0]).i\(p[1])"), text != stepText(id) else { return }
        let itemId = "s\(p[0]).i\(p[1])"
        editedSteps[id] = text
        let pseudo = it.children.enumerated().map { i, s in
            let tid = "\(itemId).t\(i)"
            return (editedSteps[tid] != nil ? "> " : "  ") + String(repeating: "  ", count: s.depth ?? 0) + (editedSteps[tid] ?? s.summary)
        }.joined(separator: "\n")
        askRewrite(itemId, it, pseudo: pseudo)
    }

    /// The reader rewrote the item's steps freely: lines that are new are the changed ones.
    func rewriteItem(_ itemId: String, to text: String) {
        guard let it = item(itemId) else { return }
        let old = Set(it.children.map { $0.summary.trimmingCharacters(in: .whitespaces) })
        let pseudo = text.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
            .map { (old.contains($0.trimmingCharacters(in: .whitespaces)) ? "  " : "> ") + $0 }.joined(separator: "\n")
        guard pseudo.contains("> ") else { return }
        askRewrite(itemId, it, pseudo: pseudo)
    }

    private func askRewrite(_ itemId: String, _ item: PseudoNode, pseudo: String) {
        stepStatus[itemId] = "Claude is rewriting the code to match…"
        pendingRewrite = nil
        struct Args: Encodable { let path, ticket, text: String; let start, end: Int; let pseudo: String }
        struct Reply: Decodable { let code: String; let steps: [PseudoStep]; let secs: Double? }
        let args = Args(path: openPath, ticket: ticket, text: text, start: item.start, end: item.end, pseudo: "\(item.head ?? "") — \(item.summary)\n" + pseudo)
        let buffer = text, path = openPath
        Task {
            do {
                let r = try await api.tool("pseudo.rewrite", args, as: Reply.self)
                guard path == openPath, buffer == text else { return }
                let from = item.start - 1, to = min(item.end, lines.count) - 1
                var new = r.code.components(separatedBy: "\n")
                if new.last == "" { new.removeLast() }
                stepStatus[itemId] = String(format: "Claude's rewrite (%.0fs) — ⏎ apply · esc discard", r.secs ?? 0)
                pendingRewrite = PendingRewrite(item: itemId, lines: from...to, code: new, steps: r.steps, diff: LineDiff.lines(Array(lines[from...to]), new))
            } catch {
                guard path == openPath else { return }
                stepStatus[itemId] = "rewrite failed: \(String(error.localizedDescription.prefix(80)))"
            }
        }
    }

    /// The panel under the function while a rewrite waits.
    var rewritePanel: RewritePanelData? {
        pendingRewrite.map { RewritePanelData(header: stepStatus[$0.item] ?? "Claude's rewrite", rows: $0.diff, below: $0.lines.upperBound + 1) }
    }

    /// ⏎: the new code replaces the function's lines as one undoable edit that leaves the caret, and the item's steps become
    /// the ones Claude returned: they are its answer for the new text, so the edit lays it out with no new question.
    func applyRewrite() {
        guard let r = pendingRewrite, let old = item(r.item) else { return }
        let all = lines
        pseudoMemo[r.code.joined(separator: "\n")] = ItemPseudo(head: old.head ?? "", outline: old.summary, steps: r.steps)
        let edit = LSP.TextEdit(span: .init(start: .init(line: r.lines.lowerBound, character: 0), end: .init(line: r.lines.upperBound, character: all[r.lines.upperBound].utf16.count)),
                                newText: r.code.joined(separator: "\n"))
        applyingRewrite = true
        if let editor { editor.apply([edit], caret: editor.caretOffset) } else { edited(LSP.apply([edit], to: text)) }
        applyingRewrite = false
        pendingRewrite = nil
        editedSteps = editedSteps.filter { !$0.key.hasPrefix(r.item + ".") }
        stepStatus[r.item] = "applied · unsaved, :w to keep"
    }

    func discardRewrite() {
        guard let r = pendingRewrite else { return }
        pendingRewrite = nil
        stepStatus[r.item] = nil
        editedSteps = editedSteps.filter { !$0.key.hasPrefix(r.item + ".") }
    }

    #if DEBUG
    /// `ADHDEV_PSEUDO_EDIT=<step id>=<new text>` rewrites that step once the pseudocode is in; `ADHDEV_PSEUDO_APPLY=1`
    /// applies the rewrite when it arrives.
    func pseudoDebug(_ env: [String: String]) {
        guard let e = env["ADHDEV_PSEUDO_EDIT"], let eq = e.range(of: "=") else { return }
        let (id, new) = (String(e[..<eq.lowerBound]), String(e[eq.upperBound...]))
        Task {
            for _ in 0..<400 where stepText(id) == nil { try? await Task.sleep(for: .milliseconds(500)) }
            try? await Task.sleep(for: .seconds(3))
            rewriteStep(id, to: new)
            guard env["ADHDEV_PSEUDO_APPLY"] == "1" else { return }
            for _ in 0..<600 where pendingRewrite == nil { try? await Task.sleep(for: .milliseconds(500)) }
            try? await Task.sleep(for: .seconds(4))
            applyRewrite()
        }
    }
    #endif
}

/// A rewrite to look at: a header, then the function's lines as a diff.
struct RewritePanel: View {
    let data: RewritePanelData

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(data.header).font(Skin.sans(12, .semibold)).foregroundStyle(Skin.amber).padding(.bottom, 4)
            ForEach(Array(data.rows.enumerated()), id: \.offset) { _, row in
                let ink = row.kind == .added ? Skin.green : row.kind == .removed ? Skin.red : Skin.dim
                Text("\(row.kind == .added ? "+" : row.kind == .removed ? "-" : " ") \(row.text)").font(Font(Skin.codeNS)).foregroundStyle(ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(row.kind == .same ? .clear : ink.opacity(0.10))
                    .lineLimit(1)
            }
        }
        .padding(10)
        .background(Skin.card)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Skin.amber.opacity(0.6), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

extension CodeTextView {
    private var x0: CGFloat { textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0) }

    /// The review panel under the function, or none. Unchanged data leaves the view alone.
    func showRewrite(_ data: RewritePanelData?) {
        let key = data.map { "\($0.header)\($0.below)\($0.rows.count)" }
        guard key != rewriteShown else { return }
        rewriteShown = key
        rewriteView?.removeFromSuperview()
        rewriteView = nil
        guard let data else { return }
        let x = textContainerOrigin.x + 24
        let width = bounds.width - x - 40
        let host = OverlayHost(rootView: RewritePanel(data: data))
        host.frame = NSRect(x: x, y: 0, width: width, height: 10)
        host.frame = NSRect(x: x, y: rowRect(line: data.below).minY + 4, width: width, height: host.fittingSize.height)
        addSubview(host)
        rewriteView = host
    }

    /// ⏎ applies a shown rewrite and esc discards it.
    func rewriteKey(_ event: NSEvent) -> Bool {
        guard let model, model.pendingRewrite != nil else { return false }
        switch event.keyCode {
        case 36: model.applyRewrite()
        case 53: model.discardRewrite()
        default: return false
        }
        return true
    }

    /// ze: a field over the step at the caret, prefilled; ⏎ sends the new text to Claude, esc puts it back.
    func editStepAtCaret() {
        guard let model, let (id, start) = model.step(at: caretLine + 1), let text = model.stepText(id) else { return }
        let row = rowRect(line: start - 1)
        let x = x0 + CGFloat(PseudoLayout.indent(model.lines[start - 1])) * Skin.codeCharW
        let field = StepField(frame: NSRect(x: x - 4, y: row.minY - 3, width: max(560, bounds.width - x - 40), height: row.height + 6))
        field.stringValue = text
        field.font = Skin.codeNS
        field.textColor = NSColor(Skin.ink)
        field.backgroundColor = NSColor(Skin.cardRaised)
        field.drawsBackground = true
        field.isBordered = true
        field.focusRingType = .none
        field.onDone = { [weak self, weak model] new in
            field.removeFromSuperview()
            if let new, !new.isEmpty { model?.rewriteStep(id, to: new) }
            if let self { self.window?.makeFirstResponder(self) }
        }
        addSubview(field)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// zE: a text box over the function's body holding its steps, one per line; ⌃s or ⌘⏎ sends it, esc drops it.
    func editItemAtCaret() {
        guard let model, let id = model.itemId(at: caretLine + 1), let item = model.item(id), let text = model.itemPseudo(id) else { return }
        let first = item.start, last = max(first + 2, item.end - 2)
        let top = rowRect(line: first), bottom = rowRect(line: last)
        let x = x0 + CGFloat(PseudoLayout.indent(model.lines[first]) + 4) * Skin.codeCharW
        let box = PseudoBox(frame: NSRect(x: x - 4, y: top.minY, width: max(600, bounds.width - x - 40), height: bottom.maxY - top.minY))
        box.string = text
        box.font = Skin.codeNS
        box.textColor = NSColor(Skin.ink)
        box.insertionPointColor = NSColor(Skin.blue)
        box.backgroundColor = NSColor(Skin.cardRaised)
        box.isRichText = false
        box.onDone = { [weak self, weak model] new in
            box.removeFromSuperview()
            if let new { model?.rewriteItem(id, to: new) }
            if let self { self.window?.makeFirstResponder(self) }
        }
        addSubview(box)
        window?.makeFirstResponder(box)
    }
}

/// ⏎ hands back the text, esc hands back nil.
final class StepField: NSTextField, NSTextFieldDelegate {
    var onDone: ((String?) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); delegate = self }
    required init?(coder: NSCoder) { nil }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { finish(stringValue); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { finish(nil); return true }
        return false
    }

    private func finish(_ s: String?) { let f = onDone; onDone = nil; f?(s) }
}

/// ⌃s or ⌘⏎ hands back the text, esc hands back nil.
final class PseudoBox: NSTextView {
    var onDone: ((String?) -> Void)?

    override func keyDown(with event: NSEvent) {
        let ch = event.charactersIgnoringModifiers ?? ""
        if event.keyCode == 53 { finish(nil); return }
        if (event.modifierFlags.contains(.control) && ch == "s") || (event.modifierFlags.contains(.command) && event.keyCode == 36) { finish(string); return }
        super.keyDown(with: event)
    }

    private func finish(_ s: String?) { let f = onDone; onDone = nil; f?(s) }
}
