import ADHDevCore
import SwiftUI

/// The end-of-block banner over the bottom of the canvas: what the block held, then the break or the way back.
struct ReviewBanner: View {
    let digest: ReviewDigest
    /// The break on offer, in minutes; nil when none is.
    let breakMin: Int?
    let takeBreak: () -> Void
    let backToChat: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Review.summary(digest)).font(Skin.sans(15, .black))
                ForEach(Review.evidence(digest), id: \.self) { Text($0).font(Skin.sans(12, .semibold)).foregroundColor(Skin.green).lineLimit(1) }
                if digest.xp > 0 { Text("+\(digest.xp) XP").font(Skin.sans(11, .heavy)).foregroundColor(Skin.purple) }
            }
            Spacer(minLength: 12)
            if let m = breakMin { NavButton(label: "Take the break · \(Formatting.mmss(TimeInterval(m * 60)))", action: takeBreak) }
            NavButton(label: "Back to chat", action: backToChat)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Skin.card).overlay(RoundedRectangle(cornerRadius: 14).stroke(Skin.ink.opacity(0.2))))
        .padding(.horizontal, 24).padding(.bottom, 52)  // above the canvas's zoom controls
    }
}
