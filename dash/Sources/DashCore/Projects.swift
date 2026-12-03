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
