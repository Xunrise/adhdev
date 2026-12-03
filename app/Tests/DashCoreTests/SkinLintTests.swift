import Foundation
import Testing

/// The views name no colour, font design, glow or colour scheme of their own: everything goes through `Skin`
/// (`Sources/CockpitDash/Skin.swift`, the only file exempt). `weight: .black` is a font weight, so `.black` alone is
/// not linted; the `Color.black` form is.
struct SkinLintTests {
    private static let banned: [(String, String)] = [
        ("a Color(red:) or Color(white:) literal", #"Color\((red|white):"#),
        ("a Color.<name> constant", #"\bColor\.(white|black|cyan|green|purple|pink|orange|yellow|gray|red|blue)\b"#),
        ("a bare colour name (use skin.ink.<token>)", #"(?<![\w.])\.(cyan|green|purple|pink|orange|yellow|gray|white|red|blue)\b"#),
        ("design: .monospaced (use skin.font(role, size, weight))", #"design:\s*\.monospaced"#),
        ("Neon.", #"\bNeon\."#),
        ("CrabArt.orange", #"CrabArt\.orange"#),
        ("preferredColorScheme(.dark) (use skin.colorScheme)", #"preferredColorScheme\(\.dark\)"#),
    ]

    private static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CockpitDash")
    }

    @Test func noViewNamesAColourFontDesignOrSchemeOfItsOwn() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Skin.swift" }
        #expect(files.count > 10)
        var hits: [String] = []
        for f in files {
            let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
            for (i, raw) in lines.enumerated() {
                let line = raw.components(separatedBy: "//").first ?? raw
                for (what, pattern) in Self.banned where line.range(of: pattern, options: .regularExpression) != nil {
                    hits.append("\(f.lastPathComponent):\(i + 1): \(what)")
                }
            }
        }
        #expect(hits.isEmpty, Comment(rawValue: hits.joined(separator: "\n")))
    }
}
