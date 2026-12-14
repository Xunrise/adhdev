import ADHDevCore

/// ␣t then a key picks the open file's language: r Rust, t TypeScript / JavaScript, s Swift, p Python, g Go, j Java, x plain
/// text, a back to detecting it from the name. The choice is kept per repo and file; it drives highlighting and which server
/// gets the file. Which-key lists them, from the registry.
@MainActor
extension EditorKeys {
    func bindLanguages(_ model: WorkbenchModel) {
        group("␣t", "file type")
        for l in Languages.all {
            bind("␣t\(l.leaderKey)", l.name) { [weak model] _ in model?.setLanguage(l.id) }
        }
        bind("␣t\(Languages.plainKey)", "plain text") { [weak model] _ in model?.setLanguage(Languages.plain) }
        bind("␣t\(Languages.autoKey)", "detect from name") { [weak model] _ in model?.setLanguage(nil) }
    }
}
