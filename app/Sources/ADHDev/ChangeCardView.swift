import ADHDevCore
import SwiftUI

/// What a turn changed: headline, one row per change with its status, and what Claude checked. A row opens the canvas.
struct ChangeCardView: View {
    let card: ChangeCard
    /// A click on a row opens the canvas on this card's leg.
    var open: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.headline).font(Skin.sans(14, .black))
            ForEach(Array(card.rows.enumerated()), id: \.offset) { _, r in
                Divider().overlay(Skin.ink.opacity(0.1))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.text).font(Skin.sans(13))
                        switch r.tag {
                        case .none: EmptyView()
                        case .notAsked: tag("Not asked for")
                        case .foundByClaude: tag("Found by Claude")
                        }
                    }
                    Spacer(minLength: 8)
                    Text(r.status).font(Skin.sans(11, .heavy)).foregroundColor(r.tone == .ok ? Skin.green : Skin.amber)
                }
                .contentShape(Rectangle()).onTapGesture(perform: open).help("Show on the route")
            }
            ForEach(card.evidence, id: \.self) { e in
                Text("✓ \(e)").font(Skin.sans(11)).foregroundColor(Skin.green)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 8).stroke(Skin.ink.opacity(0.2)))
        .frame(maxWidth: 520, alignment: .leading)
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(Skin.sans(9, .heavy)).textCase(.uppercase).foregroundColor(Skin.dim)
    }
}
