import ADHDevCore
import SwiftUI

/// Route: one card per unit of the run, with where it started red, the steps Claude took, where it ended green and
/// its change (Claude's pseudocode, or the diff). Text goes through the markdown renderer.
struct UnitRouteView: View {
    @Environment(\.skin) private var skin
    let ladder: LadderModel
    @State private var diffs: Set<Int> = []

    private var cards: [LadderUnit] { ladder.units.filter { $0.status != .todo || !$0.steps.isEmpty || $0.id == ladder.auto?.unit } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if cards.isEmpty { Text("No unit has run yet. Press Run in Automatic mode.").font(skin.font(.body, 12)).opacity(skin.dim(0.6)) }
                ForEach(cards) { card($0) }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func card(_ u: LadderUnit) -> some View {
        let live = ladder.liveRun && ladder.auto?.unit == u.id
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(u.idx). \(u.title)").font(skin.font(.title, 16, .bold))
            Text(Ladder.summary(u, runningTry: live ? ladder.auto?.attempt : nil)).font(skin.font(.label, 11, .bold))
                .foregroundColor(u.status == .passing ? skin.ink.good : u.status == .stopped ? skin.ink.danger : skin.ink.warn)
            if let red = u.redMsg { box("Started red", red, skin.ink.danger) }
            ForEach(Array(u.steps.enumerated()), id: \.offset) { _, s in step(s) }
            if let green = u.greenMsg { box("Ended green", green, skin.ink.good) }
            change(u)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(10)).fill(skin.ink.ink.opacity(0.04)).overlay(RoundedRectangle(cornerRadius: skin.r(10)).stroke(skin.ink.ink.opacity(0.1))))
    }

    private func box(_ label: String, _ text: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(skin.cased(label)).font(skin.font(.label, 10, .heavy)).foregroundColor(color)
            Text(text).font(skin.font(.code, 11)).textSelection(.enabled)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: skin.r(6)).fill(color.opacity(0.1)))
    }

    private func step(_ s: LadderUnit.Step) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(s.kind).font(skin.font(.label, 10, .heavy)).foregroundColor(skin.ink.primary).frame(width: 78, alignment: .leading)
            MarkdownView(blocks: MD.blocks(s.why.isEmpty ? s.what : "\(s.what) — \(s.why)").map(RBlock.init), size: 12)
        }
    }

    @ViewBuilder private func change(_ u: LadderUnit) -> some View {
        let diff = u.diff ?? ""
        let pseudo = u.change ?? ""
        if !diff.isEmpty || !pseudo.isEmpty {
            let showDiff = diffs.contains(u.id) && !diff.isEmpty || pseudo.isEmpty
            HStack {
                Text(skin.cased("Change")).font(skin.font(.label, 10, .heavy)).opacity(skin.dim(0.6))
                Spacer()
                if !diff.isEmpty && !pseudo.isEmpty {
                    Chip(label: "Pseudocode", on: !showDiff, color: skin.ink.primary) { diffs.remove(u.id) }
                    Chip(label: "Diff", on: showDiff, color: skin.ink.primary) { diffs.insert(u.id) }
                }
            }
            MarkdownView(blocks: MD.blocks(showDiff ? "```diff\n\(diff)\n```" : pseudo).map(RBlock.init), size: 12)
        }
    }
}
