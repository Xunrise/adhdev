import Foundation
import Testing
@testable import ADHDevCore

private func account(_ s: AccountSettings? = nil, projects: [Project] = [Project(name: "SQUER - X", items: [])], display: String? = nil) -> Account {
    Account(name: "SQUER", color: "#33d9ff", counts: Counts(open: 0, overdue: 0, waiting: 0, done: 0), projects: projects, displayName: display, settings: s)
}

struct ManageTests {
    @Test func oldPayloadsStillDecodeAndTitleFallsBack() throws {
        let b = try Board.decoder.decode(Board.self, from: fixture("board-sample"))
        #expect(b.accounts.allSatisfy { !$0.title.isEmpty })
        #expect(account(display: "  ").title == "SQUER" && account(display: "Squer GmbH").title == "Squer GmbH")
        let a = try Board.decoder.decode(Account.self, from: Data(#"{"name":"A","color":null,"counts":{"open":0,"overdue":0,"waiting":0,"done":0},"projects":[]}"#.utf8))
        #expect(a.settings == nil && a.displayName == nil)
    }

    @Test func decodesSettingsFromTheBoard() throws {
        let j = ##"{"name":"A","display_name":"Aa","color":"#33d9ff","counts":{"open":0,"overdue":0,"waiting":0,"done":0},"settings":{"due_edits":"override","archive_days":30,"default_repo":"r"},"projects":[{"name":"P","items":[],"settings":{"end_date":"2026-12-31","import_target":"x"}}]}"##
        let a = try Board.decoder.decode(Account.self, from: Data(j.utf8))
        #expect(a.displayName == "Aa" && a.settings?.dueEdits == "override" && a.settings?.archiveDays == 30 && a.settings?.defaultRepo == "r")
        #expect(a.projects[0].settings?.endDate == "2026-12-31" && a.projects[0].settings?.importTarget == "x")
    }

    @Test func countsOnlyFieldsThatDifferAndEditingBackClears() {
        var d = ManageDraft.project(Project(name: "P", items: [], settings: ProjectSettings(description: "old")))
        #expect(d.count == 0 && !d.isDirty)
        d[.description] = "new"; d[.repo] = "r"
        #expect(d.count == 2 && d.was(.description) == "old" && d.was(.repo) == "none" && d.was(.jql) == nil)
        d[.description] = "old "
        #expect(d.count == 1 && !d.changed(.description))
        d.revert()
        #expect(d.count == 0 && d[.repo] == "")
    }

    @Test func projectPayloadSendsNullForClearedAndNumbersForArchive() {
        var d = ManageDraft.project(Project(name: "P", items: [], settings: ProjectSettings(description: "old")))
        d[.description] = ""; d[.archiveDays] = "30"; d[.jiraMode] = "off"
        let p = d.payload()
        #expect(p.project == ["description": .null, "archive_days": .int(30), "jira_mode": .string("off")] && p.account.isEmpty)
    }

    @Test func accountPayloadStaysOnTheAccount() {
        var d = ManageDraft.account(account(AccountSettings(kind: "client")))
        d[.kind] = "employer"; d[.defaultRepo] = "the-factory"
        #expect(d.payload() == ManagePayload(account: ["kind": .string("employer"), "default_repo": .string("the-factory")], project: [:]))
    }

    @Test func flatSplitsAccountFieldsFromProjectFields() {
        let a = account(AccountSettings(dueEdits: "override"), projects: [Project(name: "P", items: [], settings: ProjectSettings(description: "d"))])
        var d = ManageDraft.flat(a)
        #expect(d[.accountDueEdits] == "override" && d[.accountArchiveDays] == "7" && d.count == 0)
        d[.displayName] = "Squer"; d[.accountDueEdits] = "local_only"; d[.accountArchiveDays] = "30"; d[.description] = "e"; d[.jql] = "x"
        let p = d.payload()
        #expect(p.account == ["display_name": .string("Squer"), "due_edits": .string("local_only"), "archive_days": .int(30)])
        #expect(p.project == ["description": .string("e"), "jql": .string("x"), "due_edits": .null, "archive_days": .null])
        // The slim row's due-date edit takes the same route.
        let slim = ManageDraft.payload(mode: .flat, changes: [(.dueEdits, "override")])
        #expect(slim == ManagePayload(account: ["due_edits": .string("override")], project: ["due_edits": .null]))
    }

    @Test func inheritanceResolvesProjectThenAccountThenDefault() {
        let p = Project(name: "P", items: [], settings: ProjectSettings(archiveDays: 1))
        let a = account(AccountSettings(dueEdits: "override", archiveDays: 30))
        #expect(Settings.dueEdits(account: a, project: p) == "override" && Settings.archiveDays(account: a, project: p) == 1)
        #expect(Settings.archiveDays(account: a, project: nil) == 30)
        #expect(Settings.dueEdits(account: account(), project: nil) == "write_back" && Settings.archiveDays(account: account(), project: nil) == 7)
        #expect(Settings.jiraMode(account: account(), project: nil) == nil)
    }

    @Test func singleProjectAccountsAreFlat() {
        #expect(Flat.isSingle(account()))
        #expect(!Flat.isSingle(account(projects: [])))
        #expect(!Flat.isSingle(account(projects: [Project(name: "a", items: []), Project(name: "b", items: [])])))
    }

    @Test func theColourPaletteMatchesTheDaemons() throws {
        #expect(SettingKey.paletteNames.count == SettingKey.palette.count)
        #expect(SettingKey.palette.count == 10 && Set(SettingKey.palette).count == 10)
        let rust = try String(contentsOfFile: #filePath.replacingOccurrences(of: "app/Tests/ADHDevCoreTests/ManageTests.swift", with: "backend/src/projects.rs"), encoding: .utf8)
        for hex in SettingKey.palette { #expect(rust.contains("\"\(hex)\"")) }
    }
}
