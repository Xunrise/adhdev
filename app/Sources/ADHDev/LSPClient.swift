import ADHDevCore
import Foundation

/// A language server over stdio, one per workspace. JSON-RPC bodies are untyped (`JSONSerialization`): the handful of
/// methods used don't earn a Codable layer. Framing is `LSPFrame`.
@MainActor
final class LSPClient {
    struct Diagnostic: Equatable {
        let line: Int, character: Int, endLine: Int, endCharacter: Int
        let message: String
        /// LSP severity: 1 error, 2 warning, 3 information, 4 hint.
        let severity: Int
    }

    struct Location: Equatable { let uri: String, line: Int, character: Int }

    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var decoder = LSPFrame.Decoder()
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<Any?, Never>] = [:]
    private var versions: [String: Int] = [:]
    private(set) var tokenLegend: [String] = []
    /// What the server said it can do: the `capabilities` object of its `initialize` answer (empty before it). Features check
    /// it before asking (`capabilities["renameProvider"]`, `["completionProvider"]`, …).
    private(set) var capabilities: [String: Any] = [:]
    var isRunning: Bool { process.isRunning }
    /// The server process ended, on its own or through `stop()`.
    var onExit: (() -> Void)?
    var onDiagnostics: ((String, [Diagnostic]) -> Void)?
    var onProgress: ((String) -> Void)?
    var onTokensStale: (() -> Void)?
    /// The server asked for its inlay hints to be fetched again (`workspace/inlayHint/refresh`).
    var onHintsStale: (() -> Void)?
    /// The server asks the client to apply a `WorkspaceEdit` (from a command it ran); true when it was applied.
    var onApplyEdit: ((Any?) -> Bool)?
    /// Every `$/progress` value (begin, report, end), for servers whose progress is more than a title.
    /// The server's own `wish/changed`: its state moved on (a cycle ran, the journal changed).
    var onChanged: (() -> Void)?
    var onProgressValue: (([String: Any]) -> Void)?
    /// A server drops notifications that arrive before `initialize` is answered; they wait here until then.
    private var initialized = false
    private var queued: [[String: Any]] = []

    init(executable: String, arguments: [String] = [], root: URL) throws {
        signal(SIGPIPE, SIG_IGN)  // a dead server must not take the app down
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = HelperEnvironment.make()
        process.currentDirectoryURL = root
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { @MainActor in self?.receive(data) }
        }
        process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.died() } }
        try process.run()
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        died()
    }

    /// Anything still waiting gets an empty answer, so no caller hangs on a dead server.
    private func died() {
        for c in pending.values { c.resume(returning: nil) }
        pending = [:]
        onExit?()
        onExit = nil
    }

    func initialize(root: URL) async {
        let result = await request("initialize", [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "rootUri": root.absoluteString,
            "capabilities": [
                "textDocument": [
                    "publishDiagnostics": [:] as [String: Any],
                    "hover": ["contentFormat": ["plaintext", "markdown"]],
                    "synchronization": ["didSave": true],
                    "definition": [:] as [String: Any],
                    "references": [:] as [String: Any],
                    "rename": ["prepareSupport": false],
                    // Snippets are not asked for: an item's text goes in as it is (one that is a snippet anyway is made plain).
                    "completion": ["completionItem": ["snippetSupport": false, "insertReplaceSupport": false], "contextSupport": true] as [String: Any],
                    "signatureHelp": ["signatureInformation": ["parameterInformation": ["labelOffsetSupport": true],
                                                               "activeParameterSupport": true]] as [String: Any],
                    "codeAction": ["codeActionLiteralSupport": ["codeActionKind": ["valueSet": ["", "quickfix", "refactor", "refactor.extract",
                                                                                                "refactor.inline", "refactor.rewrite", "source",
                                                                                                "source.organizeImports"]]],
                                   "isPreferredSupport": true, "disabledSupport": true] as [String: Any],
                    "documentSymbol": ["hierarchicalDocumentSymbolSupport": true],
                    "inlayHint": [:] as [String: Any],
                    "semanticTokens": [
                        "requests": ["full": true],
                        "tokenTypes": ["namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter",
                                       "variable", "property", "enumMember", "function", "method", "macro", "keyword", "comment",
                                       "string", "number", "operator", "attribute", "builtinType", "lifetime", "selfKeyword",
                                       "boolean", "escapeSequence", "formatSpecifier", "derive", "decorator"],
                        "tokenModifiers": [String](),
                        "formats": ["relative"],
                    ] as [String: Any],
                ] as [String: Any],
                "workspace": [
                    "semanticTokens": ["refreshSupport": true],
                    "workspaceEdit": ["documentChanges": true],
                    "applyEdit": true,
                    "executeCommand": [:] as [String: Any],
                    "symbol": [:] as [String: Any],
                    "inlayHint": ["refreshSupport": true],
                ] as [String: Any],
            ],
        ])
        capabilities = (result as? [String: Any])?["capabilities"] as? [String: Any] ?? [:]
        let provider = capabilities["semanticTokensProvider"] as? [String: Any]
        tokenLegend = (provider?["legend"] as? [String: Any])?["tokenTypes"] as? [String] ?? []
        initialized = true
        notify("initialized", [:])
        for m in queued { send(m) }
        queued = []
    }

    func didOpen(_ uri: String, languageID: String, text: String) {
        versions[uri] = 1
        notify("textDocument/didOpen", ["textDocument": ["uri": uri, "languageId": languageID, "version": 1, "text": text]])
    }

    func didChange(_ uri: String, text: String) {
        let v = (versions[uri] ?? 1) + 1
        versions[uri] = v
        notify("textDocument/didChange", ["textDocument": ["uri": uri, "version": v], "contentChanges": [["text": text]]])
    }

    func didSave(_ uri: String) { notify("textDocument/didSave", ["textDocument": ["uri": uri]]) }

    func didClose(_ uri: String) {
        versions[uri] = nil
        notify("textDocument/didClose", ["textDocument": ["uri": uri]])
    }

    func hover(_ uri: String, line: Int, character: Int) async -> String? {
        let r = await request("textDocument/hover", ["textDocument": ["uri": uri], "position": ["line": line, "character": character]])
        guard let contents = (r as? [String: Any])?["contents"] else { return nil }
        if let m = contents as? [String: Any] { return m["value"] as? String }
        if let list = contents as? [Any] { return list.compactMap { ($0 as? [String: Any])?["value"] as? String ?? $0 as? String }.joined(separator: "\n") }
        return contents as? String
    }

    /// The flat semantic-token array of the file (see `SemanticTokens.decode`).
    func semanticTokens(_ uri: String) async -> [Int] {
        let r = await request("textDocument/semanticTokens/full", ["textDocument": ["uri": uri]])
        return (r as? [String: Any])?["data"] as? [Int] ?? []
    }

    func definition(_ uri: String, line: Int, character: Int) async -> Location? {
        let r = await request("textDocument/definition", ["textDocument": ["uri": uri], "position": ["line": line, "character": character]])
        guard let loc = (r as? [[String: Any]])?.first ?? (r as? [String: Any]),
              let target = (loc["uri"] ?? loc["targetUri"]) as? String,
              let start = ((loc["range"] ?? loc["targetSelectionRange"]) as? [String: Any])?["start"] as? [String: Int] else { return nil }
        return Location(uri: target, line: start["line"] ?? 0, character: start["character"] ?? 0)
    }

    /// Any request, for servers with methods of their own (`wish/fileState`) and for the standard ones this class has no
    /// wrapper for (`textDocument/references`, `rename`, `completion`…). The raw `result`; nil on error or a dead server.
    func call(_ method: String, _ params: [String: Any]) async -> Any? { await request(method, params) }

    /// Any notification (`workspace/didChangeConfiguration`…); held until `initialize` is answered.
    func notification(_ method: String, _ params: [String: Any]) { notify(method, params) }

    private func request(_ method: String, _ params: [String: Any]) async -> Any? {
        guard process.isRunning else { return nil }
        let id = nextId
        nextId += 1
        return await withCheckedContinuation { c in
            pending[id] = c
            send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        }
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        let message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if initialized || method == "initialized" { send(message) } else { queued.append(message) }
    }

    private func send(_ message: [String: Any]) {
        guard process.isRunning, let body = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? input.fileHandleForWriting.write(contentsOf: LSPFrame.encode(body))
    }

    private func receive(_ data: Data) {
        for body in decoder.feed(data) {
            if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] { handle(json) }
        }
    }

    private func handle(_ m: [String: Any]) {
        if let id = m["id"] as? Int, m["method"] == nil {
            pending.removeValue(forKey: id)?.resume(returning: m["result"])
            return
        }
        // Server requests (workDoneProgress/create, configuration, refresh) need an answer or the server stalls.
        if let id = m["id"], let method = m["method"] as? String {
            if method == "workspace/semanticTokens/refresh" { onTokensStale?() }
            if method == "workspace/inlayHint/refresh" { onHintsStale?() }
            if method == "workspace/applyEdit" {
                let applied = onApplyEdit?((m["params"] as? [String: Any])?["edit"]) ?? false
                send(["jsonrpc": "2.0", "id": id, "result": ["applied": applied]])
                return
            }
            let result: Any = method == "workspace/configuration" ? [Any]() : NSNull()
            send(["jsonrpc": "2.0", "id": id, "result": result])
            return
        }
        guard let method = m["method"] as? String, let params = m["params"] as? [String: Any] else { return }
        if method == "textDocument/publishDiagnostics", let uri = params["uri"] as? String {
            let list = (params["diagnostics"] as? [[String: Any]] ?? []).compactMap { d -> Diagnostic? in
                guard let range = d["range"] as? [String: Any],
                      let s = range["start"] as? [String: Int], let e = range["end"] as? [String: Int] else { return nil }
                return Diagnostic(line: s["line"] ?? 0, character: s["character"] ?? 0, endLine: e["line"] ?? 0,
                                  endCharacter: e["character"] ?? 0, message: d["message"] as? String ?? "", severity: d["severity"] as? Int ?? 1)
            }
            onDiagnostics?(uri, list)
        } else if method == "$/progress", let value = params["value"] as? [String: Any] {
            onProgressValue?(value)
            if let title = value["title"] as? String { onProgress?(title) }
        } else if method == "wish/changed" {
            onChanged?()
        }
    }
}
