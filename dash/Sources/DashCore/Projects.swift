import Foundation

/// One row of the account view's projects table.
public struct ProjectSummary: Equatable, Identifiable, Sendable {
    public let name: String
    public let description: String
    /// The sources it is linked to: Palaver, Notion, Jira.
    public let linked: [String]
    public let open: Int
    public let overdue: Int
    /// The earliest due date of an open item that is not overdue yet.
    public let nextDue: String?
    public var id: String { name }
}

public enum ProjectTable {
    /// The rows in the board's order.
    public static func summaries(_ a: Account, today: String) -> [ProjectSummary] {
        a.projects.map { p in
            let s = p.settings ?? ProjectSettings()
            let live = p.items.filter { !$0.isDone && $0.status != .waiting }
            var linked: [String] = []
            if !ManageDraft.norm(s.palaver).isEmpty { linked.append("Palaver") }
            if !ManageDraft.norm(s.notionProject).isEmpty { linked.append("Notion") }
            let jira = Settings.jiraMode(account: a, project: p)
            if !ManageDraft.norm(s.jql).isEmpty || jira == "ingest" || jira == "daemon" { linked.append("Jira") }
            return ProjectSummary(
                name: p.name, description: ManageDraft.norm(s.description), linked: linked, open: live.count,
                overdue: live.filter(\.overdue).count, nextDue: live.compactMap(\.due).filter { $0 >= today }.min())
        }
    }

    /// The rows that fuzzy-match `query` (name, description); an empty query keeps all.
    public static func filter(_ rows: [ProjectSummary], query: String) -> [ProjectSummary] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return rows }
        return rows.filter { Fuzzy.score(query, fields: [$0.name, $0.description]) != nil }
    }
}

public enum ProjectTab: String, CaseIterable, Sendable {
    case open = "Open", waiting = "Waiting", archive = "Archive"
}

public extension ProjectTable {
    static func items(_ p: Project, tab: ProjectTab) -> [Item] {
        switch tab {
        case .open: byDue(p.items.filter { !$0.isDone && $0.status != .waiting })
        case .waiting: byDue(p.items.filter { !$0.isDone && $0.status == .waiting })
        case .archive: p.items.filter(\.isDone).sorted { ($0.doneAt ?? "") > ($1.doneAt ?? "") }
        }
    }

    static func count(_ p: Project, tab: ProjectTab) -> Int { items(p, tab: tab).count }

    /// The items that fuzzy-match `query` (title, ticket key, source); an empty query keeps all.
    static func filter(_ items: [Item], query: String) -> [Item] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
        return items.filter { Fuzzy.score(query, fields: [$0.title, $0.ticket ?? "", $0.source]) != nil }
    }

    /// Open external items that are not a local ticket yet.
    static func importable(_ p: Project) -> [Item] { items(p, tab: .open).filter { isExternal($0) && $0.ticket == nil } }

    static func isExternal(_ i: Item) -> Bool { !i.ref.hasPrefix("cockpit:") }

    /// Whether the due date can change under the effective mode. In `local_only` only tickets are editable: a cockpit
    /// ticket, or an external item that is mirrored. (The daemon enforces this too.)
    static func canEditDue(_ i: Item, mode: String) -> Bool { mode != "local_only" || !isExternal(i) || i.ticket != nil }

    /// Earlier due first, no due last; ties keep the daemon's order.
    private static func byDue(_ items: [Item]) -> [Item] {
        items.enumerated().sorted { a, b in
            switch (a.element.due, b.element.due) {
            case (let x?, let y?): x != y ? x < y : a.offset < b.offset
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }
}
