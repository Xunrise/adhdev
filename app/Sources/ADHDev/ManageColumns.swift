import ADHDevCore

/// The columns of the Manage overlay for an account, a project of a multi-project account, and a single-project
/// account (one merged overlay, no "inherit").
enum ManageColumns {
    private static func choice(_ o: Options, blank: String? = nil) -> ManageField.Kind { .choice(o, blank: blank) }

    static func account() -> [ManageColumn] {
        [
            ManageColumn(title: "Details", fields: [
                ManageField(key: .accountDescription, label: "Description"),
                ManageField(key: .kind, label: "Type", kind: choice(SettingOptions.kinds, blank: "Not set")),
                ManageField(key: .accountStatus, label: "Status", kind: choice(SettingOptions.statuses, blank: "Not set")),
            ]),
            ManageColumn(title: "People and links", fields: [
                ManageField(key: .accountContacts, label: "Contacts"),
                ManageField(key: .accountPalaver, label: "Palaver project"),
                ManageField(key: .notionClient, label: "Notion client"),
                ManageField(key: .accountJiraMode, label: "Jira mode", kind: choice(SettingOptions.jira, blank: "Not set")),
                ManageField(key: .jiraSite, label: "Jira site"),
            ]),
            ManageColumn(title: "Defaults for projects", fields: [
                ManageField(key: .accountDueEdits, label: "Due-date edits", kind: choice(SettingOptions.dueModes, blank: "Default (write back)")),
                ManageField(key: .accountArchiveDays, label: "Archive done after", kind: choice(SettingOptions.archive, blank: "Default (7 days)")),
                ManageField(key: .defaultRepo, label: "Default repo"),
            ]),
        ]
    }

    static func project() -> [ManageColumn] {
        [
            ManageColumn(title: "Details", fields: [
                ManageField(key: .description, label: "Description"),
                ManageField(key: .status, label: "Status", kind: choice(SettingOptions.statuses, blank: "Not set")),
                ManageField(key: .start, label: "Start", kind: .date),
                ManageField(key: .endDate, label: "Target end", kind: .date),
                ManageField(key: .tags, label: "Tags"),
            ]),
            ManageColumn(title: "Links", fields: [
                ManageField(key: .contacts, label: "Contacts"),
                ManageField(key: .notionProject, label: "Notion project"),
                ManageField(key: .repo, label: "Repo"),
                ManageField(key: .jiraMode, label: "Jira mode", kind: choice(SettingOptions.jira, blank: "Inherit")),
                ManageField(key: .jql, label: "JQL"),
            ]),
            ManageColumn(title: "Settings", fields: [
                ManageField(key: .archiveDays, label: "Archive done after", kind: choice(SettingOptions.archive, blank: "Inherit")),
            ]),
        ]
    }

    static func flat() -> [ManageColumn] {
        [
            ManageColumn(title: "Account", fields: [
                ManageField(key: .displayName, label: "Display name"),
                ManageField(key: .kind, label: "Type", kind: choice(SettingOptions.kinds, blank: "Not set")),
                ManageField(key: .color, label: "Colour", kind: .colour),
                ManageField(key: .accountContacts, label: "Key contacts"),
            ]),
            ManageColumn(title: "Details", fields: [
                ManageField(key: .description, label: "Description"),
                ManageField(key: .status, label: "Status", kind: choice(SettingOptions.statuses, blank: "Not set")),
                ManageField(key: .start, label: "Start", kind: .date),
                ManageField(key: .endDate, label: "Target end", kind: .date),
                ManageField(key: .tags, label: "Tags"),
            ]),
            ManageColumn(title: "Links", fields: [
                ManageField(key: .notionClient, label: "Notion client"),
                ManageField(key: .jiraSite, label: "Jira site"),
                ManageField(key: .notionProject, label: "Notion project"),
                ManageField(key: .repo, label: "Repo"),
                ManageField(key: .jiraMode, label: "Jira mode", kind: choice(SettingOptions.jira, blank: "Not set")),
                ManageField(key: .jql, label: "JQL"),
            ]),
            ManageColumn(title: "Settings", fields: [
                ManageField(key: .accountDueEdits, label: "Due-date edits", kind: choice(SettingOptions.dueModes)),
                ManageField(key: .accountArchiveDays, label: "Archive done after", kind: choice(SettingOptions.archive)),
            ]),
        ]
    }
}
