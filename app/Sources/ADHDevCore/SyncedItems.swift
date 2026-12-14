import Foundation

/// What Plan's board says about the items that sync in from Jira and GitHub: how to name them, the line under each,
/// and which of them belong to the same ticket.
public enum SyncedItems {
    /// `jira:ADH-9` is "ADH-9"; `github:acme/adhdev#63` is "#63"; any other ref is what follows its last colon.
    public static func shortKey(_ ref: String) -> String {
        let id = ref.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ref
        if let hash = id.lastIndex(of: "#") { return String(id[hash...]) }
        return id
    }

    public static func sourceLabel(_ source: String) -> String {
        switch source {
        case "jira": "Jira"
        case "github": "GitHub"
        default: source.prefix(1).uppercased() + source.dropFirst()
        }
    }

    public static func statusWord(_ s: Item.Status) -> String {
        switch s {
        case .todo: "new"
        case .doing: "in progress"
        case .backlog: "backlog"
        case .waiting: "waiting"
        case .done: "done"
        case .other(let raw): raw
        }
    }

    /// "Jira · new · Recents", plus the due date when there is one.
    public static func subtitle(_ e: Entry) -> String {
        var parts = [sourceLabel(e.item.source), statusWord(e.item.status), e.project]
        if let due = e.item.due { parts.append("due \(due)") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Two units that are one piece of work.
    public struct Link: Equatable, Identifiable, Sendable {
        /// The short keys, as the board prints them: "ADH-11 → USE-3" or "#57 ↔ ADH-9".
        public let label: String
        public let note: String
        public var id: String { label }
    }

    /// Items from outside that point at a ticket, grouped by that ticket. One item on a ticket reads "ADH-11 → USE-3";
    /// a Jira item and a pull request on the same ticket read "#57 ↔ ADH-9". Done items are left out.
    public static func linked(_ entries: [Entry]) -> [Link] {
        let outside = entries.filter { $0.item.source != "adhd" && $0.item.ticket != nil && !$0.item.isDone }
        let titles = Dictionary(uniqueKeysWithValues: entries.filter { $0.item.source == "adhd" }.compactMap { e in
            e.item.ref.hasPrefix("adhd:") ? (String(e.item.ref.dropFirst(5)), e.item.title) : nil
        })
        var out: [Link] = []
        for (ticket, group) in Dictionary(grouping: outside, by: { $0.item.ticket ?? "" }).sorted(by: { $0.key < $1.key }) {
            let sorted = group.sorted { ($0.item.source == "jira" ? 0 : 1, $0.item.ref) < ($1.item.source == "jira" ? 0 : 1, $1.item.ref) }
            let on = titles[ticket].map { "\(ticket), \($0)" } ?? ticket
            if sorted.count == 1 {
                out.append(Link(label: "\(shortKey(sorted[0].item.ref)) → \(ticket)", note: "You work on it as \(on)."))
            } else {
                for other in sorted.dropFirst() {
                    out.append(Link(label: "\(shortKey(other.item.ref)) ↔ \(shortKey(sorted[0].item.ref))", note: "The same work: \(on)."))
                }
            }
        }
        return out
    }
}
