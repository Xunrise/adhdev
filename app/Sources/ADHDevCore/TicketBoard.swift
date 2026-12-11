import Foundation

/// Pure layout of the Tickets screen: kanban columns, list sections and drag selection.
public enum TicketBoard {
    /// Done cards shown before "Show N older".
    public static let doneShown = 5

    public struct Group: Equatable, Sendable {
        public let cluster: String?
        public let rows: [TicketRow]
    }

    public struct Column: Equatable, Sendable {
        public let status: String
        public let groups: [Group]
        public var count: Int { groups.reduce(0) { $0 + $1.rows.count } }
        public var rows: [TicketRow] { groups.flatMap(\.rows) }
    }

    public struct Section: Equatable, Sendable {
        public let status: String
        public let rows: [TicketRow]
        /// Done and canceled show as one collapsed line until opened.
        public let collapsible: Bool
    }

    private static func byPriority(_ a: TicketRow, _ b: TicketRow) -> Bool {
        (a.priority, a.rank, a.key) < (b.priority, b.rank, b.key)
    }

    /// The rows that fuzzy-match `query` (title, key, project, cluster), in their order.
    public static func filter(_ rows: [TicketRow], query: String) -> [TicketRow] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return rows }
        return rows.filter { Fuzzy.score(query, fields: [$0.title, $0.key, $0.project ?? "", $0.cluster ?? ""]) != nil }
    }

    public static func columns(_ rows: [TicketRow]) -> [Column] {
        TicketDetail.statuses.map { status in
            let mine = rows.filter { $0.status == status }
            switch status {
            case "backlog", "todo":
                let clusters = Set(mine.compactMap(\.cluster)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                var groups = clusters.map { c in Group(cluster: c, rows: mine.filter { $0.cluster == c }.sorted(by: byPriority)) }
                let loose = mine.filter { $0.cluster == nil }
                if !loose.isEmpty { groups.append(Group(cluster: nil, rows: loose.sorted(by: byPriority))) }
                return Column(status: status, groups: groups)
            case "doing":
                return Column(status: status, groups: mine.isEmpty ? [] : [Group(cluster: nil, rows: mine.sorted(by: byPriority))])
            default:
                let sorted = mine.sorted { ($0.updated, $1.key) > ($1.updated, $0.key) }
                return Column(status: status, groups: sorted.isEmpty ? [] : [Group(cluster: nil, rows: sorted)])
            }
        }
    }

    public static func listSections(_ rows: [TicketRow]) -> [Section] {
        let cols = Dictionary(uniqueKeysWithValues: columns(rows).map { ($0.status, $0) })
        return ["doing", "todo", "backlog", "done", "canceled"].map {
            Section(status: $0, rows: cols[$0]?.rows ?? [], collapsible: $0 == "done" || $0 == "canceled")
        }
    }

    /// Dragging a selected card carries the whole selection; any other card goes alone.
    public static func moving(dragged: String, selection: Set<String>) -> [String] {
        selection.contains(dragged) ? selection.sorted() : [dragged]
    }
}
