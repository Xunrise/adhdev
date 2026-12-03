import Testing
@testable import ADHDevCore

private func acc(_ defaultRepo: String? = nil) -> Account {
    Account(name: "SQUER", color: nil, counts: Counts(open: 0, overdue: 0, waiting: 0, done: 0), projects: [], settings: AccountSettings(defaultRepo: defaultRepo))
}
private func proj(_ name: String, repo: String? = nil) -> Project { Project(name: name, items: [], settings: ProjectSettings(repo: repo)) }

struct ImportTargetTests {
    @Test func repoWinsThenTheAccountDefault() {
        let locals = ["the-factory", "SQUER - Recruiting"]
        #expect(ImportTarget.suggest(project: proj("SQUER - Recruiting", repo: "the-factory"), account: acc(), locals: locals) == "the-factory")
        #expect(ImportTarget.suggest(project: proj("Other"), account: acc("the-factory"), locals: locals) == "the-factory")
        #expect(ImportTarget.suggest(project: proj("Other", repo: "missing"), account: acc(), locals: locals) == nil)
    }

    @Test func exactNameBeatsCaseInsensitive() {
        let locals = ["The-Factory", "the-factory"]
        #expect(ImportTarget.suggest(project: proj("the-factory"), account: acc(), locals: locals) == "the-factory")
        #expect(ImportTarget.suggest(project: proj("The-Factory"), account: acc(), locals: locals) == "The-Factory")
    }

    @Test func ambiguityGivesNoSuggestion() {
        let locals = ["The-Factory", "the-factory"]
        #expect(ImportTarget.suggest(project: proj("THE-FACTORY"), account: acc(), locals: locals) == nil)
        #expect(ImportTarget.suggest(project: proj("SQUER - The Factory"), account: acc(), locals: locals) == nil)
    }

    @Test func caseInsensitiveAndPrefixlessNormalisedMatch() {
        #expect(ImportTarget.suggest(project: proj("Billing"), account: acc(), locals: ["billing", "x"]) == "billing")
        #expect(ImportTarget.suggest(project: proj("SQUER - The Factory"), account: acc(), locals: ["the-factory", "recruiting"]) == "the-factory")
        #expect(ImportTarget.suggest(project: proj("SQUER - Nothing"), account: acc(), locals: ["the-factory"]) == nil)
    }
}
