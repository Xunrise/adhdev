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
}
