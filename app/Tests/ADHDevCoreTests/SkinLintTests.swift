import Foundation
import Testing

/// The views use only the design-system tokens: every colour, font, face and colour scheme comes from `Skin`
/// (`Sources/ADHDev/Skin.swift`, the only file exempt). `weight: .black` is a font weight, so `.black` alone is
/// not linted; the `Color.black` form is.
struct SkinLintTests {
    private static let banned: [(String, String)] = [
        ("a Color(red:) or Color(white:) literal", #"\bN?S?Color\((red|white|hue|calibrated|srgb|deviceRed):"#),
        ("a Color(hex:) literal (use Skin.<token>, or Skin.account for a board colour)", #"\bColor\(hex:"#),
        ("a Color.<name> constant", #"\bColor\.(white|black|cyan|green|purple|pink|orange|yellow|gray|red|blue|brown|mint|teal|indigo)\b"#),
        ("an NSColor.<name> constant", #"\bNSColor\.(white|black|cyan|green|purple|orange|yellow|gray|red|blue|brown)\b"#),
        ("a bare colour name (use Skin.<token>)", #"(?<![\w.])\.(cyan|green|purple|pink|orange|yellow|gray|white|red|blue|brown|mint|teal|indigo)\b"#),
        ("a font design (use Skin.sans, Skin.mono or a named font)", #"design:\s*\."#),
        ("a system font (use Skin.sans, Skin.mono or a named font)", #"\.system\(size:|Font\.system\(|NSFont\.(systemFont|monospacedSystemFont|boldSystemFont)"#),
        ("a text style (use Skin.sans, Skin.mono or a named font)", #"\.font\(\.(largeTitle|title\d?|headline|subheadline|body|callout|caption2?|footnote)\)"#),
        ("preferredColorScheme(.dark) (use Skin.colorScheme)", #"preferredColorScheme\(\.(dark|light)\)"#),
    ]

    private static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ADHDev")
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
