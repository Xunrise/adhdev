import ADHDevCore
import Foundation
import Observation

extension Notification.Name {
    /// A language was switched on or off, got another executable, or was installed: servers and routes need another look.
    static let languagesChanged = Notification.Name("adhdev.languagesChanged")
}

/// What Settings and the editor know about the language servers: which are installed (found), which are switched off,
/// and the install in progress. One for the app; the per-repo, per-file parts are `LSPHub`'s.
@MainActor @Observable
final class LanguageStore {
    static let shared = LanguageStore()

    enum Status: Equatable { case installed(String), notFound, disabled }

    struct Job: Equatable {
        var running = true
        var lines: [String] = []
        var exit: Int32?
        var failed: Bool { exit.map { $0 != 0 } ?? false }
    }

    private(set) var found: [String: String] = [:]
    private(set) var enabled: [String: Bool] = [:]
    private(set) var custom: [String: String] = [:]
    private(set) var jobs: [String: Job] = [:]
    @ObservationIgnored let settings: LanguageSettings

    init(settings: LanguageSettings = LanguageSettings()) {
        self.settings = settings
        refresh()
    }

    /// Reads the settings again and looks for every executable.
    func refresh() {
        for l in Languages.all {
            enabled[l.id] = settings.enabled(l.id)
            custom[l.id] = settings.customPath(l.id)
            found[l.id] = ServerLocator.find(l.server, custom: custom[l.id])
        }
    }

    func status(_ l: Language) -> Status {
        guard enabled[l.id] ?? true else { return .disabled }
        return found[l.id].map(Status.installed) ?? .notFound
    }

    func setEnabled(_ on: Bool, _ l: Language) {
        settings.setEnabled(on, l.id)
        changed()
    }

    func setCustomPath(_ path: String?, _ l: Language) {
        settings.setCustomPath(path, l.id)
        changed()
    }

    /// The route of a file, for the hub.
    func route(file: String, repo: String) -> LanguageRoute { settings.route(file: file, repo: repo) { [found] in found[$0.id] } }

    private func changed() {
        refresh()
        NotificationCenter.default.post(name: .languagesChanged, object: nil)
    }

    /// Runs the language's install command in the background with a PATH that has the usual bins; the last output lines
    /// land in `jobs`, then the executable is looked for again. No command (Swift) does nothing.
    func install(_ l: Language) {
        guard let command = l.server.install, jobs[l.id]?.running != true else { return }
        run(command, for: l.id, path: ServerLocator.path(home: NSHomeDirectory(), inherited: ProcessInfo.processInfo.environment["PATH"]))
    }

    /// The install runner with the command given: what a test (or a stand-in) drives.
    func run(_ command: String, for id: String, path: String) {
        jobs[id] = Job()
        Task {
            let status = await Installer.run(command, path: path) { [weak self] lines in
                Task { @MainActor in self?.jobs[id]?.lines = lines }
            }
            jobs[id]?.running = false
            jobs[id]?.exit = status
            changed()
        }
    }
}
