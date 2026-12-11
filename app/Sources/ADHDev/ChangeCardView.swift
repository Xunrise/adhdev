import ADHDevCore
import SwiftUI

/// What a turn changed: headline, one row per change with its status, and what Claude checked. A row opens the canvas.
struct ChangeCardView: View {
    @Environment(\.skin) private var skin
    let card: ChangeCard
    /// A click on a row opens the canvas on this card's leg.
    var open: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.headline).font(skin.font(.title, 14, .black))
            ForEach(Array(card.rows.enumerated()), id: \.offset) { _, r in
                Divider().overlay(skin.ink.ink.opacity(0.1))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.text).font(skin.font(.body, 13))
                        switch r.tag {
                        case .none: EmptyView()
                        case .notAsked: tag("Not asked for")
                        case .foundByClaude: tag("Found by Claude")
                        }
                    }
                    Spacer(minLength: 8)
                    Text(r.status).font(skin.font(.label, 11, .heavy)).foregroundColor(r.tone == .ok ? skin.ink.good : skin.ink.warn)
                }
                .contentShape(Rectangle()).onTapGesture(perform: open).help("Show on the route")
            }
            ForEach(card.evidence, id: \.self) { e in
                Text("✓ \(e)").font(skin.font(.body, 11)).foregroundColor(skin.ink.good)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: skin.r(8)).stroke(skin.ink.ink.opacity(0.2)))
        .frame(maxWidth: 520, alignment: .leading)
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(skin.font(.label, 9, .heavy)).textCase(skin.caps).foregroundColor(skin.ink.muted)
    }
}
