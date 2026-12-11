import ADHDevCore
import SwiftUI

/// The editor's scrollbar, wide: a card per top-level item with its name and doc line, a coloured edge for how it changed
/// against HEAD, ticks on the right for the changed lines, and the viewport. Click or drag to scroll.
struct MinimapBar: View {
    let model: WorkbenchModel
    @Environment(\.skin) private var skin
    typealias T = Tuning.Editor

    var body: some View {
        let v = model.viewport
        let count = max(model.text.components(separatedBy: "\n").count, 1)
        let lineHeight = v.content > 0 ? v.content / Double(count) : 16
        GeometryReader { g in
            let h = Double(g.size.height)
            ZStack(alignment: .topLeading) {
                ForEach(Minimap.cards(model.items, changes: model.changes), id: \.item.start) { card in
                    let f = Minimap.frame(start: card.item.start, length: card.item.length, lineCount: count, lineHeight: lineHeight, height: h)
                    cardView(card, height: max(f.height - 1, 2)).offset(y: f.y)
                }
                if let c = model.changes, !model.wish.active { ticks(c, count: count, lineHeight: lineHeight, size: g.size) }
                RoundedRectangle(cornerRadius: 3).fill(skin.ink.primary.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(skin.ink.primary.opacity(0.55), lineWidth: 1))
                    .frame(height: max(v.height * h / max(v.content, h), 8))
                    .offset(y: v.offset * h / max(v.content, h))
                    .allowsHitTesting(false)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                model.scrollTarget = Minimap.scrollOffset(clickY: Double(d.location.y), lineCount: count, lineHeight: lineHeight, height: h, viewport: v.height)
            })
        }
        .frame(width: T.minimapWidth)
        .background(skin.ink.shade.opacity(0.2))
        .overlay(alignment: .leading) { Rectangle().fill(skin.ink.ink.opacity(0.1)).frame(width: 1) }
    }

    private func cardView(_ card: Minimap.Card, height: Double) -> some View {
        var edge: Color = switch card.edge {
        case .added: skin.ink.good
        case .modified: skin.ink.warn
        case .unchanged: skin.ink.ink.opacity(0.18)
        }
        // In a wishlang project the edge says who wrote the item instead of its git state.
        if let wish = model.wish.file {
            edge = switch wish.edge(from: card.item.start, to: card.item.end) {
            case .prototype: skin.ink.warn.opacity(0.5)
            case .generated: skin.ink.primary.opacity(0.3)
            case .yours: skin.ink.ink.opacity(0.18)
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            if height >= T.minimapNameHeight { Text(card.item.name).font(skin.font(.code, 9.5)).foregroundStyle(skin.ink.ink).lineLimit(1) }
            if height >= T.minimapDocHeight, !card.item.doc.isEmpty {
                Text(card.item.doc).font(skin.font(.label, 10)).foregroundStyle(skin.ink.muted)
            }
        }
        .padding(.leading, 8).padding(.trailing, 6).padding(.top, 1)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .topLeading)
        .clipped()
        .background(skin.ink.shade.opacity(0.5))
        .overlay(alignment: .leading) { Rectangle().fill(edge).frame(width: 3) }
    }

    private func ticks(_ c: LineChanges, count: Int, lineHeight: Double, size: CGSize) -> some View {
        let scale = Double(size.height) / max(Double(count) * lineHeight, Double(size.height))
        return ZStack(alignment: .topLeading) {
            ForEach(Array(c.added.union(c.modified)).sorted(), id: \.self) { line in
                Rectangle().fill(c.added.contains(line) ? skin.ink.good : skin.ink.warn)
                    .frame(width: T.minimapTickWidth, height: max(2, lineHeight * scale))
                    .offset(x: size.width - T.minimapTickWidth, y: Double(line) * lineHeight * scale)
            }
            ForEach(c.deleted.sorted(), id: \.self) { line in
                Rectangle().fill(skin.ink.danger).frame(width: 6, height: 2)
                    .offset(x: size.width - 6, y: Double(line) * lineHeight * scale - 1)
            }
        }
        .allowsHitTesting(false)
    }
}
