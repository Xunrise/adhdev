import ADHDevCore
import Foundation
import Observation

/// The language servers of one repo: one `LSPClient` per (repo root, language), started on the first file of that language
/// and stopped when the language is switched off. A file goes to the server its `LanguageRoute` names (`ADHDevCore`:
/// the extension or file name, the user's per-file override, the Settings switch, whether the executable exists).
///
/// For features built on top (references, rename, completion, code actions, symbols, hints, signature help):
///
///     if let s = hub.ready(for: path) {                       // the running, initialised server of this file, or nil
///         guard s.supports("renameProvider") else { return }  // what the server said in `initialize`
///         let r = await s.request("textDocument/rename", ["textDocument": ["uri": s.uri(path)], …])
///     }
///
/// `Server.client` is the raw `LSPClient`. Open documents stay in sync through `open`, `changed`, `saved` (the workbench calls
/// them); a feature only sends requests.
@MainActor @Observable
final class LSPHub {
    @MainActor @Observable
    final class Server {
        let language: Language
        let key: ServerKey
        let root: URL
        let client: LSPClient
        let executable: String
        fileprivate(set) var ready = false
        /// "starting", "ready", or the server's own progress title.
        fileprivate(set) var status = "starting"
        /// The URIs the server has open.
        @ObservationIgnored fileprivate var documents: Set<String> = []

        fileprivate init(language: Language, key: ServerKey, root: URL, client: LSPClient, executable: String) {
            (self.language, self.key, self.root, self.client, self.executable) = (language, key, root, client, executable)
        }

        func uri(_ path: String) -> String { root.appendingPathComponent(path).absoluteString }

        /// The path inside the repo of a `file://` URI of this server, nil outside it.
        func path(ofURI uri: String) -> String? {
            guard uri.hasPrefix(root.absoluteString) else { return nil }
            let path = String(uri.dropFirst(root.absoluteString.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return path.removingPercentEncoding ?? path
        }

        var capabilities: [String: Any] { client.capabilities }

        /// Whether the server's capabilities name `provider` with something other than `false`.
        func supports(_ provider: String) -> Bool {
            switch capabilities[provider] {
            case nil: false
            case let b as Bool: b
            default: true
            }
        }

        /// Any request (`textDocument/references`, `textDocument/rename`…): the raw `result`, nil on an error or a dead server.
        func request(_ method: String, _ params: [String: Any]) async -> Any? { ready ? await client.call(method, params) : nil }

        func notify(_ method: String, _ params: [String: Any]) { client.notification(method, params) }

        // MARK: Documents

        fileprivate func open(_ path: String, text: String) {
            guard ready else { return }
            let u = uri(path)
            if documents.contains(u) { client.didChange(u, text: text); return }
            documents.insert(u)
            client.didOpen(u, languageID: language.languageID(for: path), text: text)
            client.didSave(u)
        }

        fileprivate func close(_ path: String) {
            let u = uri(path)
            guard documents.remove(u) != nil else { return }
            client.didClose(u)
        }

        fileprivate func has(_ path: String) -> Bool { documents.contains(uri(path)) }
    }

    let store: LanguageStore
    private(set) var root: URL?
    private(set) var servers: [ServerKey: Server] = [:]
    /// Bumped when a file's language choice changes, so views that read a route or language update (the choice is in `UserDefaults`).
    private(set) var choices = 0
    /// A document and the server it is open in.
    @ObservationIgnored private var openIn: [String: ServerKey] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// Diagnostics for a file of the repo, from whichever server sent them.
    @ObservationIgnored var onDiagnostics: ((String, [LSPClient.Diagnostic]) -> Void)?
    /// A server finished `initialize`, or its tokens went stale.
    @ObservationIgnored var onReady: ((Server) -> Void)?
    @ObservationIgnored var onTokensStale: (() -> Void)?
    /// A server wants its inlay hints fetched again.
    @ObservationIgnored var onHintsStale: (() -> Void)?
    /// A server asks for a `WorkspaceEdit` to be applied (a command it ran); answers whether it was.
    @ObservationIgnored var onApplyEdit: ((Server, Any?) -> Bool)?
    /// Settings or an install changed the routes: whoever shows a file looks again.
    @ObservationIgnored var onRoutesChanged: (() -> Void)?

    init(store: LanguageStore? = nil) {
        self.store = store ?? .shared
        observer = NotificationCenter.default.addObserver(forName: .languagesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.routesChanged() }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func attach(root: URL?) {
        if root?.path != self.root?.path { stopAll() }
        self.root = root
    }

    // MARK: Routing

    private var repo: String { root?.path ?? "" }

    func route(for path: String) -> LanguageRoute {
        _ = choices
        guard root != nil else { return .none }
        return store.route(file: path, repo: repo)
    }

    /// The language of the file: the user's override, else its name. Independent of the server being installed.
    func language(for path: String) -> Language? {
        _ = choices
        return Languages.detect(path, override: store.settings.override(repo: repo, file: path))
    }

    /// The user's per-file language choice, if any.
    func override(for path: String) -> String? { _ = choices; return store.settings.override(repo: repo, file: path) }

    /// The file's server when it is running (maybe still starting).
    func server(for path: String) -> Server? {
        if case .server(_, let key, _) = route(for: path) { return servers[key] }
        return nil
    }

    /// The file's server once `initialize` is answered: what a request needs.
    func ready(for path: String) -> Server? { server(for: path).flatMap { $0.ready ? $0 : nil } }

    /// What the editor says about the file's server.
    func status(for path: String) -> String {
        switch route(for: path) {
        case .none: "no language server"
        case .disabled(let l): "\(l.server.name) disabled"
        case .missing(let l): "\(l.server.name) not found"
        case .server(let l, let key, _): servers[key].map { "\(l.server.name) \($0.status)" } ?? "\(l.server.name) idle"
        }
    }

    // MARK: Starting and stopping

    /// The server of the file's language, started now if it is not running. Nil for plain text, a disabled language or a
    /// missing executable.
    @discardableResult
    func ensure(for path: String) -> Server? {
        guard let root, case .server(let language, let key, let exe) = route(for: path) else { return nil }
        if let s = servers[key] { return s }
        guard let client = try? LSPClient(executable: exe, arguments: language.server.args, root: root) else { return nil }
        let server = Server(language: language, key: key, root: root, client: client, executable: exe)
        servers[key] = server
        client.onDiagnostics = { [weak self, weak server] uri, list in
            guard let path = server?.path(ofURI: uri) else { return }
            self?.onDiagnostics?(path, list)
        }
        client.onProgress = { [weak server] title in if server?.ready == true { server?.status = title } }
        client.onTokensStale = { [weak self] in self?.onTokensStale?() }
        client.onHintsStale = { [weak self] in self?.onHintsStale?() }
        // Hints asked for while the server was still indexing came back empty; not every server says when to ask again.
        client.onProgressValue = { [weak self] v in if v["kind"] as? String == "end" { self?.onHintsStale?() } }
        client.onApplyEdit = { [weak self, weak server] edit in
            guard let self, let server else { return false }
            return onApplyEdit?(server, edit) ?? false
        }
        client.onExit = { [weak self, weak server] in
            guard let self, let server, self.servers[key] === server else { return }
            self.servers[key] = nil
            self.openIn = self.openIn.filter { $0.value != key }
        }
        Task {
            await client.initialize(root: root)
            guard servers[key] === server, client.isRunning else { return }
            server.ready = true
            server.status = "ready"
            onReady?(server)
        }
        return server
    }

    func stop(_ key: ServerKey) {
        guard let s = servers.removeValue(forKey: key) else { return }
        for (path, k) in openIn where k == key { onDiagnostics?(path, []) }
        openIn = openIn.filter { $0.value != key }
        s.client.onExit = nil
        s.client.stop()
    }

    func stopAll() {
        for key in Array(servers.keys) { stop(key) }
    }

    /// Stops the servers whose language is off, lost its executable or took another one.
    private func routesChanged() {
        for (key, s) in servers {
            let wanted = store.enabled[key.language] ?? true
            if !wanted || store.found[key.language] == nil || store.found[key.language] != s.executable { stop(key) }
        }
        onRoutesChanged?()
    }

    // MARK: Documents

    /// The open buffer goes to its server (started lazily); a server it was open in before the language changed forgets it.
    func open(_ path: String, text: String) {
        let target: ServerKey? = if case .server(_, let k, _) = route(for: path) { k } else { nil }
        if let old = openIn[path], old != target { servers[old]?.close(path); openIn[path] = nil }
        guard let target, let s = ensure(for: path) else { return }
        s.open(path, text: text)
        if s.ready { openIn[path] = target }
    }

    /// An edit of the open buffer; a server that has not opened the file yet gets it all from `open` once ready.
    func changed(_ path: String, text: String) {
        guard let s = ready(for: path), s.has(path) else { return }
        s.client.didChange(s.uri(path), text: text)
    }

    func saved(_ path: String) {
        guard let s = ready(for: path), s.has(path) else { return }
        s.client.didSave(s.uri(path))
    }

    /// The user's per-file choice: a language id, `Languages.plain`, or nil for detection again. Persists per repo.
    func setLanguage(_ id: String?, for path: String) {
        store.settings.setOverride(id, repo: repo, file: path)
        choices += 1
    }
}
