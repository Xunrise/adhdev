import Foundation

/// The language server's answers the editor's features show, decoded from the untyped JSON, and the choices made over
/// them.
extension LSP {
    // MARK: Completion

    public struct CompletionItem: Equatable, Sendable {
        public var label: String
        public var detail: String?
        /// LSP `CompletionItemKind` (3 function, 6 variable, 22 struct…).
        public var kind: Int?
        public var filterText: String
        public var sortText: String
        /// What goes in when there is no `edit`: `insertText`, else the label; a snippet as plain text.
        public var insertText: String
        public var edit: TextEdit?
        public var additionalEdits: [TextEdit]

        public init(label: String, detail: String? = nil, kind: Int? = nil, filterText: String? = nil, sortText: String? = nil,
                    insertText: String? = nil, edit: TextEdit? = nil, additionalEdits: [TextEdit] = []) {
            self.label = label
            self.detail = detail
            self.kind = kind
            self.filterText = filterText ?? label
            self.sortText = sortText ?? label
            self.insertText = insertText ?? label
            self.edit = edit
            self.additionalEdits = additionalEdits
        }
    }

    /// `CompletionItem[]` or a `CompletionList`; `incomplete` asks for a new request as the word grows.
    public static func completions(_ any: Any?) -> (items: [CompletionItem], incomplete: Bool) {
        let list = any as? [String: Any]
        let raw = list?["items"] as? [[String: Any]] ?? any as? [[String: Any]] ?? []
        let items = raw.compactMap { d -> CompletionItem? in
            guard let label = d["label"] as? String else { return nil }
            let snippet = d["insertTextFormat"] as? Int == 2
            let plain = { (s: String) in snippet ? Self.plainSnippet(s) : s }
            let edit = textEdit(d["textEdit"]).map { TextEdit(span: $0.span, newText: plain($0.newText)) }
            return CompletionItem(label: label, detail: d["detail"] as? String, kind: d["kind"] as? Int, filterText: d["filterText"] as? String,
                                  sortText: d["sortText"] as? String, insertText: (d["insertText"] as? String).map(plain), edit: edit,
                                  additionalEdits: (d["additionalTextEdits"] as? [Any] ?? []).compactMap(textEdit))
        }
        return (items, list?["isIncomplete"] as? Bool ?? false)
    }

    /// A snippet as plain text: `${1:name}` keeps `name`, `${1|a,b|}` keeps `a`, `$1` and `$0` go, `\$` is `$`.
    public static func plainSnippet(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        func parse(until end: Character?) {
            while i < s.endIndex {
                let c = s[i]
                if let end, c == end { return }
                if c == "\\", s.index(after: i) < s.endIndex {
                    out.append(s[s.index(after: i)])
                    i = s.index(i, offsetBy: 2)
                } else if c == "$", s.index(after: i) < s.endIndex {
                    let n = s.index(after: i)
                    if s[n].isNumber {
                        i = n
                        while i < s.endIndex, s[i].isNumber { i = s.index(after: i) }
                    } else if s[n] == "{" {
                        i = s.index(after: n)
                        while i < s.endIndex, s[i].isNumber || s[i].isLetter || s[i] == "_" { i = s.index(after: i) }
                        if i < s.endIndex, s[i] == ":" {
                            i = s.index(after: i)
                            parse(until: "}")
                        } else if i < s.endIndex, s[i] == "|" {
                            // A choice: its first option.
                            i = s.index(after: i)
                            var first = true
                            while i < s.endIndex, s[i] != "|" {
                                if s[i] == "," { first = false } else if first { out.append(s[i]) }
                                i = s.index(after: i)
                            }
                            while i < s.endIndex, s[i] != "}" { i = s.index(after: i) }
                        }
                        if i < s.endIndex { i = s.index(after: i) }
                    } else {
                        out.append(c)
                        i = n
                    }
                } else {
                    out.append(c)
                    i = s.index(after: i)
                }
            }
        }
        parse(until: nil)
        return out
    }

    /// The items for the word typed so far, best first: a match at the start in the same case, then at the start in any
    /// case, then a fuzzy match by score; the server's `sortText` breaks ties. An empty word keeps them all, by `sortText`.
    public static func rank(_ items: [CompletionItem], prefix: String) -> [CompletionItem] {
        let lower = prefix.lowercased()
        return items.compactMap { item -> (CompletionItem, Int, Int)? in
            if prefix.isEmpty { return (item, 0, 0) }
            if item.filterText.hasPrefix(prefix) { return (item, 2, 0) }
            if item.filterText.lowercased().hasPrefix(lower) { return (item, 1, 0) }
            return Fuzzy.score(prefix, item.filterText).map { (item, 0, $0) }
        }
        .sorted { ($0.1, $0.2) != ($1.1, $1.2) ? ($0.1, $0.2) > ($1.1, $1.2) : ($0.0.sortText, $0.0.label) < ($1.0.sortText, $1.0.label) }
        .map(\.0)
    }

    /// A few letters for an item's kind, as the list shows it.
    public static func kindTag(_ kind: Int?) -> String {
        switch kind {
        case 2, 3: "fn"
        case 4: "new"
        case 5: "field"
        case 6: "let"
        case 7, 22: "type"
        case 8: "trait"
        case 9: "mod"
        case 10: "prop"
        case 13: "enum"
        case 14: "kw"
        case 15: "snip"
        case 20: "case"
        case 21: "const"
        case 25: "T"
        default: ""
        }
    }

    // MARK: Diagnostics

    /// `]d` and `[d`: the first diagnostic after `from` (before it, going back), wrapping round the file; nil when there is
    /// none other than at `from` itself.
    public static func nextDiagnostic(from: Position, in positions: [Position], forward: Bool) -> Position? {
        let sorted = positions.sorted()
        if forward { return sorted.first { $0 > from } ?? sorted.first { $0 != from } }
        return sorted.last { $0 < from } ?? sorted.last { $0 != from }
    }

    // MARK: Symbols

    public struct Symbol: Equatable, Sendable {
        public var name: String
        /// LSP `SymbolKind` (12 function, 23 struct…).
        public var kind: Int
        /// The item it is in (a type, a module), or for a workspace symbol what the server says it is in.
        public var container: String?
        /// Nil for the open document's own symbols.
        public var uri: String?
        public var position: Position
        /// How deep it is nested in a document's outline.
        public var depth: Int
    }

    /// `SymbolInformation[]`, `WorkspaceSymbol[]` (a location may come without a range) or a document's `DocumentSymbol[]`
    /// tree, flattened in order with each one's depth and parent.
    public static func symbols(_ any: Any?) -> [Symbol] {
        var out: [Symbol] = []
        func walk(_ list: [[String: Any]], depth: Int, parent: String?) {
            for d in list {
                guard let name = d["name"] as? String else { continue }
                let kind = d["kind"] as? Int ?? 0
                if let loc = d["location"] as? [String: Any] {
                    let start = span(loc["range"])?.start ?? Position(line: 0, character: 0)
                    out.append(Symbol(name: name, kind: kind, container: d["containerName"] as? String, uri: loc["uri"] as? String, position: start, depth: 0))
                } else if let range = span(d["selectionRange"]) ?? span(d["range"]) {
                    out.append(Symbol(name: name, kind: kind, container: parent, uri: nil, position: range.start, depth: depth))
                    walk(d["children"] as? [[String: Any]] ?? [], depth: depth + 1, parent: name)
                }
            }
        }
        walk(any as? [[String: Any]] ?? [], depth: 0, parent: nil)
        return out
    }

    /// The innermost function or method (`SymbolKind` 6, 9, 12) of a document's raw `DocumentSymbol` tree that holds `line`:
    /// its name and where its name starts. `symbols` flattens the ranges away, so this walks the tree itself.
    public static func enclosingFunction(line: Int, in tree: Any?) -> (name: String, at: Position)? {
        var best: (name: String, at: Position)?
        func walk(_ list: [[String: Any]]) {
            for d in list {
                guard let r = span(d["range"]), r.start.line <= line, line <= r.end.line else { continue }
                if [6, 9, 12].contains(d["kind"] as? Int ?? 0), let n = d["name"] as? String, let sel = span(d["selectionRange"]) { best = (n, sel.start) }
                walk(d["children"] as? [[String: Any]] ?? [])
            }
        }
        walk(tree as? [[String: Any]] ?? [])
        return best
    }

    // MARK: Call hierarchy

    /// A `CallHierarchyItem`: a function the call hierarchy names.
    public struct CallItem: Equatable, Sendable {
        public var name: String
        public var uri: String
        /// The whole function, and its name.
        public var range: Span
        public var selectionRange: Span
        public var detail: String?
        /// The item as the server sent it (it has a `data` the server needs back), JSON.
        public var raw: Data
        /// The item to send back to the server in `callHierarchy/incomingCalls` or `outgoingCalls`.
        public var request: Any? { try? JSONSerialization.jsonObject(with: raw) }
    }

    /// A call: the function at the other end of it (the caller, or what is called) and where in the caller the calls are.
    public struct Call: Equatable, Sendable {
        public var item: CallItem
        public var sites: [Span]
    }

    private static func callItem(_ any: Any?) -> CallItem? {
        guard let d = any as? [String: Any], let name = d["name"] as? String, let uri = d["uri"] as? String,
              let range = span(d["range"]), let sel = span(d["selectionRange"]),
              let raw = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return nil }
        return CallItem(name: name, uri: uri, range: range, selectionRange: sel, detail: d["detail"] as? String, raw: raw)
    }

    /// `prepareCallHierarchy`: the items at a position.
    public static func callItems(_ any: Any?) -> [CallItem] { (any as? [Any] ?? []).compactMap(callItem) }

    /// `callHierarchy/incomingCalls`: who calls the item.
    public static func incomingCalls(_ any: Any?) -> [Call] { calls(any, key: "from") }

    /// `callHierarchy/outgoingCalls`: what the item calls (`sites` are in the item).
    public static func outgoingCalls(_ any: Any?) -> [Call] { calls(any, key: "to") }

    private static func calls(_ any: Any?, key: String) -> [Call] {
        (any as? [[String: Any]] ?? []).compactMap { d in
            callItem(d[key]).map { Call(item: $0, sites: (d["fromRanges"] as? [Any] ?? []).compactMap(span)) }
        }
    }

    public static func symbolTag(_ kind: Int) -> String {
        switch kind {
        case 2: "mod"
        case 5, 23: "struct"
        case 6, 9, 12: "fn"
        case 7, 8: "field"
        case 10: "enum"
        case 11: "trait"
        case 13: "let"
        case 14: "const"
        case 22: "case"
        case 26: "type"
        default: "·"
        }
    }

    // MARK: Code actions

    public struct Command {
        public var title: String
        public var command: String
        public var arguments: [Any]
    }

    public struct CodeAction {
        public var title: String
        public var kind: String?
        public var preferred: Bool
        /// Why it can't be applied here; shown, not applied.
        public var disabled: String?
        public var edit: [FileEdit]
        public var command: Command?
    }

    /// `(Command | CodeAction)[]`.
    public static func codeActions(_ any: Any?) -> [CodeAction] {
        (any as? [[String: Any]] ?? []).compactMap { d in
            guard let title = d["title"] as? String else { return nil }
            // A bare `Command` has its command name as a string; a `CodeAction` names a `Command` object.
            if let name = d["command"] as? String {
                return CodeAction(title: title, kind: nil, preferred: false, disabled: nil, edit: [],
                                  command: Command(title: title, command: name, arguments: d["arguments"] as? [Any] ?? []))
            }
            let cmd = (d["command"] as? [String: Any]).flatMap { c in
                (c["command"] as? String).map { Command(title: c["title"] as? String ?? title, command: $0, arguments: c["arguments"] as? [Any] ?? []) }
            }
            return CodeAction(title: title, kind: d["kind"] as? String, preferred: d["isPreferred"] as? Bool ?? false,
                              disabled: (d["disabled"] as? [String: Any])?["reason"] as? String, edit: workspaceEdit(d["edit"]), command: cmd)
        }
    }

    // MARK: Inlay hints

    public struct InlayHint: Equatable, Sendable {
        public var position: Position
        public var label: String
        /// 1 a type, 2 a parameter name.
        public var kind: Int?
        public var paddingLeft: Bool
        public var paddingRight: Bool

        /// The label with its padding, as drawn.
        public var text: String { (paddingLeft ? " " : "") + label + (paddingRight ? " " : "") }
    }

    /// A hint where it is drawn: after the character before `offset` (a UTF-16 offset), as one text.
    public struct PlacedHint: Equatable, Sendable {
        public var offset: Int
        public var text: String
        public init(offset: Int, text: String) { (self.offset, self.text) = (offset, text) }
    }

    /// `InlayHint[]`; a label made of parts is their values joined.
    public static func inlayHints(_ any: Any?) -> [InlayHint] {
        (any as? [[String: Any]] ?? []).compactMap { d in
            guard let p = position(d["position"]) else { return nil }
            let label = d["label"] as? String ?? (d["label"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }.joined()
            guard !label.isEmpty else { return nil }
            return InlayHint(position: p, label: label, kind: d["kind"] as? Int, paddingLeft: d["paddingLeft"] as? Bool ?? false,
                             paddingRight: d["paddingRight"] as? Bool ?? false)
        }
    }

    /// Where the hints sit in a text with these line starts: by offset, hints at one place joined. A hint at a line's start
    /// has no character before it to hang on, and one past its line's end or outside the text is stale: both are dropped.
    public static func place(_ hints: [InlayHint], starts: [Int], length: Int) -> [PlacedHint] {
        var at: [Int: String] = [:]
        for h in hints {
            guard h.position.line >= 0, h.position.line < starts.count, h.position.character > 0 else { continue }
            let lineEnd = h.position.line + 1 < starts.count ? starts[h.position.line + 1] - 1 : length
            let offset = starts[h.position.line] + h.position.character
            guard offset <= lineEnd else { continue }
            at[offset, default: ""] += h.text
        }
        return at.keys.sorted().map { PlacedHint(offset: $0, text: at[$0]!) }
    }

    // MARK: Signature help

    public struct Signature: Equatable, Sendable {
        public var label: String
        /// The active parameter's place in `label`, in UTF-16 offsets.
        public var active: Range<Int>?
    }

    /// The active signature of a `SignatureHelp`, with its active parameter located in the label (a parameter's label is a
    /// substring of it, or a pair of offsets). Nil for no signatures.
    public static func signature(_ any: Any?) -> Signature? {
        guard let h = any as? [String: Any], let sigs = h["signatures"] as? [[String: Any]], !sigs.isEmpty else { return nil }
        let sig = sigs[min(max(0, h["activeSignature"] as? Int ?? 0), sigs.count - 1)]
        guard let label = sig["label"] as? String else { return nil }
        let params = sig["parameters"] as? [[String: Any]] ?? []
        let index = sig["activeParameter"] as? Int ?? h["activeParameter"] as? Int ?? 0
        guard index >= 0, index < params.count else { return Signature(label: label, active: nil) }
        let p = params[index]["label"]
        if let pair = p as? [Int], pair.count == 2, pair[0] <= pair[1], pair[1] <= label.utf16.count { return Signature(label: label, active: pair[0]..<pair[1]) }
        guard let name = p as? String, !name.isEmpty else { return Signature(label: label, active: nil) }
        let ns = label as NSString
        // Parameters are inside the parentheses: look from the first `(`, so a name that is also the function's is not hit.
        let open = ns.range(of: "(").location
        let from = open == NSNotFound ? 0 : open
        let r = ns.range(of: name, range: NSRange(location: from, length: ns.length - from))
        return Signature(label: label, active: r.location == NSNotFound ? nil : r.location..<NSMaxRange(r))
    }
}
