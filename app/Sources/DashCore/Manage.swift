import Foundation

/// A value sent to a settings tool: text, a number or null (clears the setting).
public enum JSONValue: Encodable, Equatable, Sendable {
    case string(String), int(Int), null
    indirect case object([String: JSONValue])

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .null: try c.encodeNil()
        case .object(let o): try c.encode(o)
        }
    }
}

public enum SettingLevel: Sendable { case account, project }

/// One setting: its field name in the tools, the level it is stored at, and whether a project's value can inherit.
public struct SettingKey: Hashable, Sendable {
    public let level: SettingLevel
    public let field: String
    /// A project may leave it unset to take the account's value.
    public let inheritable: Bool

    init(_ level: SettingLevel, _ field: String, inheritable: Bool = false) {
        self.level = level; self.field = field; self.inheritable = inheritable
    }

    /// Fields whose project value is a number.
    var isNumber: Bool { field == "archive_days" }

    public static let displayName = SettingKey(.account, "display_name")
    public static let color = SettingKey(.account, "color")
    public static let kind = SettingKey(.account, "kind")
    public static let accountDescription = SettingKey(.account, "description")
    public static let accountStatus = SettingKey(.account, "status")
    public static let accountContacts = SettingKey(.account, "contacts")
    public static let accountPalaver = SettingKey(.account, "palaver")
    public static let notionClient = SettingKey(.account, "notion_client")
    public static let accountJiraMode = SettingKey(.account, "jira_mode")
    public static let jiraSite = SettingKey(.account, "jira_site")
    public static let accountDueEdits = SettingKey(.account, "due_edits")
    public static let accountArchiveDays = SettingKey(.account, "archive_days")
    public static let defaultRepo = SettingKey(.account, "default_repo")

    public static let description = SettingKey(.project, "description")
    public static let status = SettingKey(.project, "status")
    public static let start = SettingKey(.project, "start")
    public static let endDate = SettingKey(.project, "end_date")
    public static let tags = SettingKey(.project, "tags")
    public static let contacts = SettingKey(.project, "contacts")
    public static let palaver = SettingKey(.project, "palaver")
    public static let notionProject = SettingKey(.project, "notion_project")
    public static let repo = SettingKey(.project, "repo")
    public static let jiraMode = SettingKey(.project, "jira_mode", inheritable: true)
    public static let jql = SettingKey(.project, "jql")
    public static let dueEdits = SettingKey(.project, "due_edits", inheritable: true)
    public static let archiveDays = SettingKey(.project, "archive_days", inheritable: true)
    public static let importTarget = SettingKey(.project, "import_target")

    /// The values a choice setting takes.
    public static let kinds = ["employer", "client", "personal"]
    public static let statuses = ["active", "paused", "closed"]
    public static let jiraModes = ["ingest", "daemon", "off"]
    public static let dueModes = ["write_back", "override", "local_only"]
    public static let archiveChoices = [1, 7, 30]
    /// What the colours are called, in the same order as `palette`.
    public static let paletteNames = ["Cyan", "Orange", "Green", "Purple", "Pink", "Blue", "Teal", "Red", "Slate", "Yellow"]
    /// The account colours the daemon accepts (`ACCOUNT_PALETTE`).
    public static let palette = ["#33d9ff", "#ff8c26", "#4dff80", "#bf66ff", "#ff59b3", "#4da6ff", "#26d9a6", "#ff5a5a", "#b3bfd9", "#e6e64d"]
}

/// What a save sends: the account's fields and the project's. A level with nothing to say stays empty.
public struct ManagePayload: Equatable, Sendable {
    public var account: [String: JSONValue] = [:]
    public var project: [String: JSONValue] = [:]
    public init(account: [String: JSONValue] = [:], project: [String: JSONValue] = [:]) { self.account = account; self.project = project }
}

/// The Manage overlay's edits. Values are text; blank means unset (null). `count` is the number of fields whose draft
/// differs from the saved value, and editing one back to its saved value takes it out again.
public struct ManageDraft: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// The account's own settings.
        case account
        /// One project of a multi-project account; unset values inherit.
        case project
        /// A single-project account shown as one: nothing inherits, the account-level defaults live on the account.
        case flat
    }

    public let mode: Mode
    public let keys: [SettingKey]
    private let saved: [SettingKey: String]
    public private(set) var draft: [SettingKey: String]

    static func norm(_ s: String?) -> String { s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    private init(mode: Mode, values: [SettingKey: String?]) {
        self.mode = mode
        keys = values.keys.sorted { ($0.level == .account ? 0 : 1, $0.field) < ($1.level == .account ? 0 : 1, $1.field) }
        saved = values.mapValues(Self.norm)
        draft = saved
    }

    /// Nothing to edit; the placeholder before an overlay is opened.
    public static let empty = ManageDraft(mode: .account, values: [:])

    public static func account(_ a: Account) -> ManageDraft {
        let s = a.settings ?? AccountSettings()
        return ManageDraft(mode: .account, values: [
            .accountDescription: s.description, .kind: s.kind, .accountStatus: s.status, .accountContacts: s.contacts,
            .accountPalaver: s.palaver, .notionClient: s.notionClient, .accountJiraMode: s.jiraMode, .jiraSite: s.jiraSite,
            .accountDueEdits: s.dueEdits, .accountArchiveDays: s.archiveDays.map(String.init), .defaultRepo: s.defaultRepo,
        ])
    }

    public static func project(_ p: Project) -> ManageDraft {
        let s = p.settings ?? ProjectSettings()
        return ManageDraft(mode: .project, values: [
            .description: s.description, .status: s.status, .start: s.start, .endDate: s.endDate, .tags: s.tags,
            .contacts: s.contacts, .notionProject: s.notionProject, .repo: s.repo, .jiraMode: s.jiraMode, .jql: s.jql,
            .archiveDays: s.archiveDays.map(String.init),
        ])
    }

    /// The merged form of a single-project account. Due-date edits and the archive window show their effective value.
    public static func flat(_ a: Account) -> ManageDraft {
        let acc = a.settings ?? AccountSettings(), p = a.projects.first?.settings ?? ProjectSettings()
        return ManageDraft(mode: .flat, values: [
            .displayName: a.displayName, .kind: acc.kind, .color: a.color, .accountContacts: acc.contacts,
            .notionClient: acc.notionClient, .jiraSite: acc.jiraSite,
            .accountDueEdits: Settings.dueEdits(account: a, project: a.projects.first),
            .accountArchiveDays: String(Settings.archiveDays(account: a, project: a.projects.first)),
            .description: p.description, .status: p.status, .start: p.start, .endDate: p.endDate, .tags: p.tags,
            .notionProject: p.notionProject, .repo: p.repo, .jiraMode: p.jiraMode ?? acc.jiraMode, .jql: p.jql,
        ])
    }

    public subscript(_ k: SettingKey) -> String {
        get { draft[k] ?? "" }
        set { draft[k] = newValue }
    }

    public func changed(_ k: SettingKey) -> Bool { Self.norm(draft[k]) != saved[k] }
    public var count: Int { keys.filter(changed).count }
    public var isDirty: Bool { count > 0 }

    /// The saved value, for the "was: …" line; nil when the field is unchanged. A blank saved value reads "none".
    public func was(_ k: SettingKey) -> String? {
        guard changed(k) else { return nil }
        let v = saved[k] ?? ""
        return v.isEmpty ? "none" : v
    }

    public mutating func revert() { draft = saved }

    public func payload() -> ManagePayload {
        Self.payload(mode: mode, changes: keys.filter(changed).map { ($0, draft[$0] ?? "") })
    }

    /// The payload for `changes` made in `mode`. In flat mode the inheritable fields go to the account and the
    /// project's own value is cleared in the same save, so a second project finds the account's default.
    public static func payload(mode: Mode, changes: [(SettingKey, String)]) -> ManagePayload {
        var out = ManagePayload()
        for (k, raw) in changes {
            let t = norm(raw)
            let v: JSONValue = t.isEmpty ? .null : (k.isNumber ? Int(t).map(JSONValue.int) ?? .null : .string(t))
            if mode == .flat, ["due_edits", "archive_days"].contains(k.field) {
                out.account[k.field] = v; out.project[k.field] = .null
            } else if k.level == .account {
                out.account[k.field] = v
            } else {
                out.project[k.field] = v
            }
        }
        return out
    }
}

/// Resolved settings, for display only: the daemon enforces them.
public enum Settings {
    public static let defaultDueEdits = "write_back"
    public static let defaultArchiveDays = 7

    public static func dueEdits(account: Account, project: Project?) -> String {
        project?.settings?.dueEdits ?? account.settings?.dueEdits ?? defaultDueEdits
    }

    public static func archiveDays(account: Account, project: Project?) -> Int {
        project?.settings?.archiveDays ?? account.settings?.archiveDays ?? defaultArchiveDays
    }

    /// The Jira mode in force; nil when neither level sets one.
    public static func jiraMode(account: Account, project: Project?) -> String? {
        project?.settings?.jiraMode ?? account.settings?.jiraMode
    }
}

public enum Flat {
    /// An account with exactly one board project is shown as one entity.
    public static func isSingle(_ a: Account) -> Bool { a.projects.count == 1 }
}
