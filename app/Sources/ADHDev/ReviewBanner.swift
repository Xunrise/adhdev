import ADHDevCore
import SwiftUI

/// The end-of-block banner over the bottom of the canvas: what the block held, then the break or the way back.
struct ReviewBanner: View {
    @Environment(\.skin) private var skin
    let digest: ReviewDigest
    /// The break on offer, in minutes; nil when none is.
    let breakMin: Int?
    let takeBreak: () -> Void
    let backToChat: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Review.summary(digest)).font(skin.font(.title, 15, .black))
                ForEach(Review.evidence(digest), id: \.self) { Text($0).font(skin.font(.body, 12, .semibold)).foregroundColor(skin.ink.good).lineLimit(1) }
                if digest.xp > 0 { Text("+\(digest.xp) XP").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.xp) }
            }
            Spacer(minLength: 12)
            if let m = breakMin { NavButton(label: "Take the break · \(Formatting.mmss(TimeInterval(m * 60)))", action: takeBreak) }
            NavButton(label: "Back to chat", action: backToChat)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: skin.r(14)).fill(skin.ink.shade).overlay(RoundedRectangle(cornerRadius: skin.r(14)).stroke(skin.ink.ink.opacity(0.2))))
        .padding(.horizontal, 24).padding(.bottom, 52)  // above the canvas's zoom controls
    }
}
