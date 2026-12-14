import Foundation

/// How to run and install one language server. Data only: every language is an entry of `Languages.all`.
public struct LanguageServer: Equatable, Sendable {
    /// "rust-analyzer".
    public let name: String
    public let executable: String
    public let args: [String]
    /// A shell command that installs it; nil when there is none (see `installNote`).
    public let install: String?
    /// Shown instead of an Install button when `install` is nil ("comes with Xcode").
    public let installNote: String?
    /// Places to look besides the PATH and the usual ones; `~/` is the home directory.
    public let extraDirs: [String]
    /// Also look in every rustup toolchain's own `bin` (`~/.cargo/bin/rust-analyzer` is a proxy that fails when the active
    /// toolchain lacks the component).
    public let rustup: Bool

    public init(name: String, executable: String, args: [String] = [], install: String?, installNote: String? = nil,
                extraDirs: [String] = [], rustup: Bool = false) {
        (self.name, self.executable, self.args, self.install, self.installNote, self.extraDirs, self.rustup) =
            (name, executable, args, install, installNote, extraDirs, rustup)
    }
}

public struct Language: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let extensions: [String]
    /// Whole file names that mean this language (no extension to go by).
    public let filenames: [String]
    /// LSP `languageId` of a file, by extension; `languageID` for the rest.
    public let languageIDs: [String: String]
    public let languageID: String
    /// The key after ␣t that picks it for the open file.
    public let leaderKey: Character
    /// The tree-sitter grammar (`Syntax`) that highlights it, if one is bundled.
    public let syntax: String?
    public let server: LanguageServer

    public init(id: String, name: String, extensions: [String], leaderKey: Character, filenames: [String] = [],
                languageIDs: [String: String] = [:], languageID: String? = nil, syntax: String? = nil, server: LanguageServer) {
        (self.id, self.name, self.extensions, self.filenames, self.languageIDs, self.leaderKey, self.syntax, self.server) =
            (id, name, extensions, filenames, languageIDs, leaderKey, syntax, server)
        self.languageID = languageID ?? id
    }

    /// The LSP `languageId` to open `path` with.
    public func languageID(for path: String) -> String {
        languageIDs[(path as NSString).pathExtension.lowercased()] ?? languageID
    }
}

public enum Languages {
    /// The override value that says "no language": no server, no highlighting.
    public static let plain = "plain"
    /// ␣t then these: back to detection, and plain text.
    public static let autoKey: Character = "a", plainKey: Character = "x"

    public static let all: [Language] = [
        Language(id: "rust", name: "Rust", extensions: ["rs"], leaderKey: "r", syntax: "rust",
                 server: LanguageServer(name: "rust-analyzer", executable: "rust-analyzer", install: "rustup component add rust-analyzer",
                                        extraDirs: ["/opt/homebrew/bin", "/usr/local/bin"], rustup: true)),
        Language(id: "typescript", name: "TypeScript / JavaScript", extensions: ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"], leaderKey: "t",
                 filenames: ["Jakefile"],
                 languageIDs: ["tsx": "typescriptreact", "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascriptreact"],
                 languageID: "typescript",
                 server: LanguageServer(name: "typescript-language-server", executable: "typescript-language-server", args: ["--stdio"],
                                        install: "npm i -g typescript-language-server typescript")),
        Language(id: "swift", name: "Swift", extensions: ["swift"], leaderKey: "s",
                 server: LanguageServer(name: "sourcekit-lsp", executable: "sourcekit-lsp", install: nil, installNote: "comes with Xcode",
                                        extraDirs: ["/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin",
                                                    "/Library/Developer/CommandLineTools/usr/bin", "/usr/bin"])),
        Language(id: "python", name: "Python", extensions: ["py", "pyi"], leaderKey: "p", filenames: ["SConstruct", "SConscript", "wscript"],
                 server: LanguageServer(name: "pyright", executable: "pyright-langserver", args: ["--stdio"], install: "npm i -g pyright")),
        Language(id: "go", name: "Go", extensions: ["go"], leaderKey: "g", server: LanguageServer(name: "gopls", executable: "gopls",
                 install: "go install golang.org/x/tools/gopls@latest", extraDirs: ["~/go/bin"])),
        Language(id: "java", name: "Java", extensions: ["java"], leaderKey: "j", syntax: "java",
                 server: LanguageServer(name: "jdtls", executable: "jdtls", install: "brew install jdtls")),
    ]

    public static func language(id: String) -> Language? { all.first { $0.id == id } }

    /// The language of `path`: the user's override first (`plain` is "none"; an id no longer in the registry is ignored), then a
    /// whole file name, then the extension.
    public static func detect(_ path: String, override: String? = nil) -> Language? {
        if let override, override == plain { return nil }
        if let override, let l = language(id: override) { return l }
        let name = (path as NSString).lastPathComponent
        if let l = all.first(where: { $0.filenames.contains(name) }) { return l }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : all.first { $0.extensions.contains(ext) }
    }
}

// MARK: - Settings

/// Per-language settings and per-file overrides, in `UserDefaults` like the rest of `Prefs`.
public struct LanguageSettings {
    public static let overridesKey = "lang.overrides"
    public static func enabledKey(_ id: String) -> String { "lsp.\(id).on" }
    public static func pathKey(_ id: String) -> String { "lsp.\(id).path" }

    let defaults: UserDefaults
    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func enabled(_ id: String) -> Bool { defaults.object(forKey: Self.enabledKey(id)) as? Bool ?? true }
    public func setEnabled(_ on: Bool, _ id: String) { defaults.set(on, forKey: Self.enabledKey(id)) }

    /// The user's own executable, or nil (an empty string is nil).
    public func customPath(_ id: String) -> String? {
        let p = (defaults.string(forKey: Self.pathKey(id)) ?? "").trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? nil : p
    }
    public func setCustomPath(_ path: String?, _ id: String) {
        if let path, !path.trimmingCharacters(in: .whitespaces).isEmpty { defaults.set(path, forKey: Self.pathKey(id)) }
        else { defaults.removeObject(forKey: Self.pathKey(id)) }
    }

    private var overrides: [String: [String: String]] { defaults.dictionary(forKey: Self.overridesKey) as? [String: [String: String]] ?? [:] }

    /// The language id (or `Languages.plain`) the user chose for `file` of the repo at `repo`.
    public func override(repo: String, file: String) -> String? { overrides[repo]?[file] }

    /// nil takes the override away: the file goes back to detection.
    public func setOverride(_ id: String?, repo: String, file: String) {
        var all = overrides
        all[repo, default: [:]][file] = id
        if all[repo]?.isEmpty == true { all[repo] = nil }
        defaults.set(all, forKey: Self.overridesKey)
    }
}

// MARK: - Finding the server

public enum ServerLocator {
    /// The places a GUI app's PATH lacks: the user's bins, Homebrew, and where npm puts global tools.
    public static func commonDirs(home: String, fm: FileManager = .default) -> [String] {
        let node = ((try? fm.contentsOfDirectory(atPath: home + "/.nvm/versions/node")) ?? []).sorted().reversed().map { "\(home)/.nvm/versions/node/\($0)/bin" }
        return [home + "/.local/bin", home + "/.cargo/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin", home + "/.volta/bin"] + node
    }

    /// `PATH` for an install or a server: the common places, then the inherited one.
    public static func path(home: String, inherited: String?, fm: FileManager = .default) -> String {
        (commonDirs(home: home, fm: fm) + (inherited ?? "").split(separator: ":").map(String.init)).joined(separator: ":")
    }

    /// The server's executable: the user's custom path when it exists (and nothing else then), else the first hit among the
    /// rustup toolchains, the language's own dirs, the common dirs and the inherited PATH.
    public static func find(_ server: LanguageServer, custom: String? = nil, home: String = NSHomeDirectory(),
                            inheritedPath: String? = ProcessInfo.processInfo.environment["PATH"], fm: FileManager = .default) -> String? {
        if let custom {
            let p = custom.hasPrefix("~/") ? home + custom.dropFirst() : custom
            return fm.isExecutableFile(atPath: p) ? p : nil
        }
        var dirs: [String] = []
        if server.rustup {
            dirs += ((try? fm.contentsOfDirectory(atPath: home + "/.rustup/toolchains")) ?? []).sorted().map { "\(home)/.rustup/toolchains/\($0)/bin" }
        }
        dirs += server.extraDirs.map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 }
        dirs += path(home: home, inherited: inheritedPath, fm: fm).split(separator: ":").map(String.init)
        return dirs.map { "\($0)/\(server.executable)" }.first { fm.isExecutableFile(atPath: $0) }
    }
}

// MARK: - Routing

/// Which server a file goes to: one per (repo root, language).
public struct ServerKey: Hashable, Sendable {
    public let root: String
    public let language: String
    public init(root: String, language: String) { (self.root, self.language) = (root, language) }
}

public enum LanguageRoute: Equatable, Sendable {
    /// No language: plain text.
    case none
    /// The language's server is switched off in Settings.
    case disabled(Language)
    /// Enabled, but no executable was found.
    case missing(Language)
    case server(Language, ServerKey, executable: String)

    public var language: Language? {
        switch self {
        case .none: nil
        case .disabled(let l), .missing(let l), .server(let l, _, _): l
        }
    }
}

public extension LanguageSettings {
    /// The route of `file` in the repo at `repo`; `found` says where a language's server is installed.
    func route(file: String, repo: String, found: (Language) -> String?) -> LanguageRoute {
        guard let language = Languages.detect(file, override: override(repo: repo, file: file)) else { return .none }
        guard enabled(language.id) else { return .disabled(language) }
        guard let exe = found(language) else { return .missing(language) }
        return .server(language, ServerKey(root: repo, language: language.id), executable: exe)
    }
}

// MARK: - Installing

public enum Installer {
    /// Last lines of the output kept for display.
    public static let tail = 4

    /// Runs `command` in a shell with `path` as PATH, off the main thread. `onLines` gets the last `tail` lines of the
    /// merged output each time it grows. Returns the exit status (-1 when it could not start).
    public static func run(_ command: String, path: String, onLines: @escaping @Sendable ([String]) -> Void) async -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        let buffer = LineTail()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if !data.isEmpty { onLines(buffer.add(data)) }
        }
        return await withCheckedContinuation { c in
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                // What was still in the pipe when it ended.
                if let rest = try? pipe.fileHandleForReading.readToEnd(), !rest.isEmpty { onLines(buffer.add(rest)) }
                c.resume(returning: proc.terminationStatus)
            }
            do { try p.run() } catch { onLines([error.localizedDescription]); c.resume(returning: -1) }
        }
    }

    private final class LineTail: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        func add(_ data: Data) -> [String] {
            lock.lock(); defer { lock.unlock() }
            text += String(decoding: data, as: UTF8.self)
            if text.count > 4096 { text = String(text.suffix(4096)) }
            return Array(text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(Installer.tail))
        }
    }
}
