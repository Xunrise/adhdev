import ADHDevCore
import SwiftUI

/// The editor's scrollbar, wide, drawn as the design draws it: a card per top-level item with its name, ★ and a line of
/// description, an edge colour for how it changed, ticks on the right for the changed lines, and the viewport. Click or
/// drag to scroll. Edges and ticks come from the model's `MarkSource`s.
struct MinimapBar: View {
    let model: WorkbenchModel
    @State private var hovered: Int?
    typealias T = Tuning.Marks

    var body: some View {
        let lines = model.lineCount
        let contentH = max(CGFloat(lines) * Skin.codeLineH, 1)
        let viewportH = model.viewport.height
        let offsetY = model.viewport.offset
        let sources = model.markSources
        let tiles = Minimap.tiles(model.items, lineCount: lines, lead: model.leadName)
        let task = model.taskItems.file == model.openPath ? model.taskItems : nil
        GeometryReader { g in
            let scale = g.size.height / max(contentH, g.size.height)
            ZStack(alignment: .topLeading) {
                ForEach(tiles, id: \.start) { t in
                    card(t, task: task, sources: sources, height: max(CGFloat(t.length) * Skin.codeLineH * scale - 1, 2))
                        .offset(y: CGFloat(t.start) * Skin.codeLineH * scale)
                }
                ForEach(Array(sources.flatMap { $0.ticks() }.enumerated()), id: \.offset) { _, t in
                    let w = CGFloat(t.deleted ? T.deletedTickW : T.tickW)
                    Rectangle().fill(t.color)
                        .frame(width: w, height: t.deleted ? 2 : max(2, CGFloat(t.count) * Skin.codeLineH * scale))
                        .offset(x: g.size.width - w, y: CGFloat(t.line) * Skin.codeLineH * scale - (t.deleted ? 1 : 0))
                }
                RoundedRectangle(cornerRadius: 3).fill(Skin.focusTint)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Skin.blue.opacity(0x8c / 255), lineWidth: 1))
                    .frame(height: max(viewportH * scale, 8))
                    .offset(y: offsetY * scale)
                    .allowsHitTesting(false)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                model.scrollTarget = Minimap.scrollOffset(clickY: Double(d.location.y), lineCount: lines, lineHeight: Double(Skin.codeLineH),
                                                          height: Double(g.size.height), viewport: Double(viewportH))
            })
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    hovered = tiles.last { CGFloat($0.start) * Skin.codeLineH * scale <= p.y }?.start
                } else { hovered = nil }
            }
        }
        .background(Skin.win)
        .overlay(alignment: .leading) { Rectangle().fill(Skin.line).frame(width: 1) }
    }

    private func card(_ t: CodeItem, task: TaskItems?, sources: [any MarkSource], height: CGFloat) -> some View {
        let related = task?.related.contains(t.name) == true
        let edge = sources.lazy.compactMap { $0.edge(lines: t.start...t.end) }.first ?? Skin.lineStrong
        // The ticket's own description of an item replaces its doc comment.
        let desc = task?.notes[t.name] ?? t.doc
        return VStack(alignment: .leading, spacing: 0) {
            if height >= 11 {
                HStack(spacing: 3) {
                    Text(t.name).font(Skin.minimap).foregroundStyle(Skin.ink)
                    if related { Text("★").font(Skin.sans(9)).foregroundStyle(Skin.amber) }
                }
            }
            if height >= 26, !desc.isEmpty { Text(desc).font(Skin.sans(10)).foregroundStyle(Skin.soft).lineSpacing(0) }
        }
        .lineLimit(nil)
        .padding(.leading, 8).padding(.trailing, 6).padding(.top, 1)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .topLeading)
        .clipped()
        .background(hovered == t.start ? Skin.cardRaised : Skin.card)
        .overlay(alignment: .leading) { Rectangle().fill(edge).frame(width: 3) }
        .opacity(task.map { !$0.related.isEmpty && !related } == true ? Skin.opacityIrrelevant : 1)
    }
}
