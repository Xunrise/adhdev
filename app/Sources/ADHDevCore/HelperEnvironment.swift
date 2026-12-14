import Foundation

/// The environment for helper processes the app spawns. A GUI app inherits launchd's minimal PATH, which has neither
/// `~/.local/bin`, `~/.cargo/bin` nor Homebrew, so the tools the helpers call in turn (wishlang, cargo, rust-analyzer)
/// would not be found.
public enum HelperEnvironment {
    public static func make(base: [String: String] = ProcessInfo.processInfo.environment,
                            home: String = NSHomeDirectory()) -> [String: String] {
        let extra = ["\(home)/.local/bin", "\(home)/.cargo/bin", "/opt/homebrew/bin"]
        let have = (base["PATH"] ?? "").split(separator: ":").map(String.init)
        var env = base
        env["PATH"] = (have + extra.filter { !have.contains($0) }).joined(separator: ":")
        return env
    }
}
