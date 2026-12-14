import Foundation
import Testing
@testable import ADHDevCore

private func suite() -> UserDefaults {
    let name = "LanguagesTests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

struct LanguageDetectionTests {
    @Test func theExtensionPicksTheLanguage() {
        #expect(Languages.detect("src/lib.rs")?.id == "rust")
        #expect(Languages.detect("web/App.TSX")?.id == "typescript")
        #expect(Languages.detect("a/b/index.js")?.id == "typescript")
        #expect(Languages.detect("Sources/App.swift")?.id == "swift")
        #expect(Languages.detect("PaymentService.java")?.id == "java")
        #expect(Languages.detect("README.md") == nil)
        #expect(Languages.detect("Makefile") == nil)
    }

    @Test func aWholeFilenameWinsOverNoExtension() {
        #expect(Languages.detect("tools/SConstruct")?.id == "python")
    }

    @Test func anOverrideBeatsTheNameAndPlainMeansNone() {
        #expect(Languages.detect("notes.txt", override: "typescript")?.id == "typescript")
        #expect(Languages.detect("lib.rs", override: "go")?.id == "go")
        #expect(Languages.detect("lib.rs", override: Languages.plain) == nil)
        // An id the registry no longer has falls back to detection.
        #expect(Languages.detect("lib.rs", override: "cobol")?.id == "rust")
    }

    @Test func theLSPLanguageIDFollowsTheExtension() {
        let ts = Languages.language(id: "typescript")!
        #expect(ts.languageID(for: "a.ts") == "typescript")
        #expect(ts.languageID(for: "a.tsx") == "typescriptreact")
        #expect(ts.languageID(for: "a.mjs") == "javascript")
        #expect(Languages.language(id: "rust")!.languageID(for: "a.rs") == "rust")
    }

    @Test func everyLanguageHasAnInstallCommandOrANote() {
        for l in Languages.all {
            #expect(l.server.install != nil || l.server.installNote != nil, "\(l.id)")
        }
        #expect(Set(Languages.all.map(\.id)).count == Languages.all.count)
        // No two languages claim the same extension.
        let exts = Languages.all.flatMap(\.extensions)
        #expect(Set(exts).count == exts.count)
    }

    @Test func theLeaderKeysAfterSpaceTAreDistinct() {
        let keys = Languages.all.map(\.leaderKey) + [Languages.autoKey, Languages.plainKey]
        #expect(Set(keys).count == keys.count)
    }
}

struct LanguageSettingsTests {
    @Test func everyLanguageIsEnabledUntilSwitchedOff() {
        let s = LanguageSettings(suite())
        #expect(s.enabled("rust"))
        s.setEnabled(false, "rust")
        #expect(!s.enabled("rust"))
        #expect(s.enabled("go"))
    }

    @Test func aBlankCustomPathIsNone() {
        let s = LanguageSettings(suite())
        #expect(s.customPath("go") == nil)
        s.setCustomPath("/opt/gopls", "go")
        #expect(s.customPath("go") == "/opt/gopls")
        s.setCustomPath("  ", "go")
        #expect(s.customPath("go") == nil)
    }

    @Test func overridesAreKeptPerRepoAndFile() {
        let s = LanguageSettings(suite())
        s.setOverride("typescript", repo: "/r/a", file: "x.txt")
        s.setOverride(Languages.plain, repo: "/r/a", file: "lib.rs")
        #expect(s.override(repo: "/r/a", file: "x.txt") == "typescript")
        #expect(s.override(repo: "/r/b", file: "x.txt") == nil)
        s.setOverride(nil, repo: "/r/a", file: "x.txt")
        #expect(s.override(repo: "/r/a", file: "x.txt") == nil)
        #expect(s.override(repo: "/r/a", file: "lib.rs") == Languages.plain)
    }

    @Test func theLanguagesSectionResetsTheStoredKeys() {
        let d = suite()
        LanguageSettings(d).setEnabled(false, "rust")
        Prefs.reset(.languages, in: d)
        #expect(LanguageSettings(d).enabled("rust"))
    }
}

struct ServerLocatorTests {
    private func home(with files: [String]) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("locator-\(UUID().uuidString)").path
        for f in files {
            let url = URL(fileURLWithPath: dir + "/" + f)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        return dir
    }

    @Test func findsAServerInTheCommonDirsEvenWithAnEmptyPATH() throws {
        let h = try home(with: [".local/bin/pyright-langserver", ".npm-global/bin/typescript-language-server"])
        let py = Languages.language(id: "python")!.server
        #expect(ServerLocator.find(py, home: h, inheritedPath: "") == h + "/.local/bin/pyright-langserver")
        let ts = Languages.language(id: "typescript")!.server
        #expect(ServerLocator.find(ts, home: h, inheritedPath: "") == h + "/.npm-global/bin/typescript-language-server")
        #expect(ServerLocator.find(Languages.language(id: "go")!.server, home: h, inheritedPath: "") == nil)
    }

    @Test func aRustupToolchainBeatsTheProxy() throws {
        let h = try home(with: [".cargo/bin/rust-analyzer", ".rustup/toolchains/stable/bin/rust-analyzer"])
        let ra = Languages.language(id: "rust")!.server
        #expect(ServerLocator.find(ra, home: h, inheritedPath: "") == h + "/.rustup/toolchains/stable/bin/rust-analyzer")
    }

    @Test func aCustomPathIsTheOnlyPlaceLookedAt() throws {
        let h = try home(with: [".cargo/bin/rust-analyzer", "mine/ra"])
        let ra = Languages.language(id: "rust")!.server
        #expect(ServerLocator.find(ra, custom: h + "/mine/ra", home: h, inheritedPath: "") == h + "/mine/ra")
        #expect(ServerLocator.find(ra, custom: h + "/mine/missing", home: h, inheritedPath: "") == nil)
    }

    @Test func theInstallPathHasTheUsualBinsBeforeTheInheritedOne() {
        let p = ServerLocator.path(home: "/h", inherited: "/usr/bin:/bin").split(separator: ":").map(String.init)
        #expect(p.prefix(4) == ["/h/.local/bin", "/h/.cargo/bin", "/opt/homebrew/bin", "/usr/local/bin"])
        #expect(p.suffix(2) == ["/usr/bin", "/bin"])
    }
}

struct LanguageRouteTests {
    private let repo = "/work/app"

    private func route(_ file: String, _ s: LanguageSettings, installed: Set<String> = ["rust", "typescript"]) -> LanguageRoute {
        s.route(file: file, repo: repo) { installed.contains($0.id) ? "/bin/\($0.server.executable)" : nil }
    }

    @Test func filesOfOneLanguageShareOneServerPerRepo() {
        let s = LanguageSettings(suite())
        let a = route("src/a.ts", s), b = route("web/b.tsx", s), c = route("x.js", s)
        #expect(a == b && b == c)
        guard case .server(let l, let key, let exe) = a else { Issue.record("not a server: \(a)"); return }
        #expect(l.id == "typescript" && key == ServerKey(root: repo, language: "typescript") && exe == "/bin/typescript-language-server")
        #expect(route("src/lib.rs", s) != a)
        // The same language in another repo is another server.
        let other = s.route(file: "a.ts", repo: "/work/other") { _ in "/bin/x" }
        #expect(other != a)
    }

    @Test func anOverrideMovesAFileToAnotherServer() {
        let s = LanguageSettings(suite())
        #expect(route("notes.txt", s) == .none)
        s.setOverride("typescript", repo: repo, file: "notes.txt")
        #expect(route("notes.txt", s).language?.id == "typescript")
        s.setOverride(Languages.plain, repo: repo, file: "src/lib.rs")
        #expect(route("src/lib.rs", s) == .none)
    }

    @Test func aDisabledLanguageGetsNoServerAndAMissingOneSaysSo() {
        let s = LanguageSettings(suite())
        #expect(route("main.go", s) == .missing(Languages.language(id: "go")!))
        s.setEnabled(false, "rust")
        #expect(route("lib.rs", s) == .disabled(Languages.language(id: "rust")!))
        // Disabled wins over missing.
        s.setEnabled(false, "go")
        #expect(route("main.go", s) == .disabled(Languages.language(id: "go")!))
    }
}

struct InstallerTests {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var v: [String] = []
        func set(_ l: [String]) { lock.lock(); v = l; lock.unlock() }
        var last: [String] { lock.lock(); defer { lock.unlock() }; return v }
    }

    @Test func runsAStandInCommandAndKeepsTheLastLines() async {
        let seen = Lines()
        let status = await Installer.run("for i in 1 2 3 4 5 6; do echo line$i; done; echo oops 1>&2", path: "/usr/bin:/bin") { seen.set($0) }
        #expect(status == 0)
        #expect(seen.last == ["line4", "line5", "line6", "oops"])
    }

    @Test func reportsAFailureAndUsesTheGivenPATH() async {
        let seen = Lines()
        let status = await Installer.run("echo $PATH; exit 3", path: "/h/.local/bin:/bin") { seen.set($0) }
        #expect(status == 3)
        #expect(seen.last == ["/h/.local/bin:/bin"])
    }
}
