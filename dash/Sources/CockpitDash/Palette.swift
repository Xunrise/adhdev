import DashCore
import SwiftUI

enum Neon {
    static let bg = Color(red: 0.02, green: 0.03, blue: 0.07)
    static let amber = Color(red: 1, green: 0.75, blue: 0.2)
    static let red = Color(red: 1, green: 0.25, blue: 0.3)
    /// Breaks.
    static let rest = Color(red: 0.4, green: 0.8, blue: 1)
    static let fallback = Color(red: 0.6, green: 0.7, blue: 1)

    /// The account's own colour from the board (`#rrggbb`), else a neutral blue.
    static func color(_ account: Account) -> Color { account.color.flatMap(Color.init(hex:)) ?? fallback }
}

extension Color {
    init?(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}
