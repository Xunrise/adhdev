import ADHDevCore
import SwiftUI

/// The route looked back on, never decided on: what you said, what Claude did, what backs it, and your post-its.
/// Pan by scroll or drag, zoom by pinch or ⌘/⌃ scroll. What shows depends on the zoom (`ZoomLevel`); only the
/// selected card shows detail. Notes can be dragged; the drop is stored with `note.update`.
struct RouteCanvas: View {
    @Environment(\.skin) private var skin
    let route: RouteGraph
    let notes: [Note]
    /// The ticket's title: the label of the box that holds the whole session.
    let title: String
    let act: (String, NoteArgs) -> Void
    @Binding var open: Int?
    let post: (Note) -> AnyView
    /// The card to select and centre on when the canvas opens; nil fits the whole route.
    var focus: String?
    /// Back to the chat at a card (nil: the chat as it was).
    let openChat: (String?) -> Void
    @State private var scale = 1.0
    @State private var offset = CGSize.zero
    @State private var size = CGSize.zero
    @State private var selected: String?
    @State private var hover: CGPoint?
    @State private var panStart: CGSize?
    @State private var lastMagnification = 1.0
    @State private var dragged: (id: Int, by: CGSize)?
    @State private var scroll = ScrollTap()

    private var layout: RouteLayout { RouteLayout(route, notes: notes) }
    private var groups: RouteGroups { RouteGroups(route, title: title) }
    /// Each group on its own: boxes where a group's children would not hold their labels, cards where they do.
    private var vis: RouteGroups.Visible { groups.visible(layout: layout, scale: scale) }
    /// Close adds change rows and evidence to the cards.
    private var level: ZoomLevel { scale >= ZoomLevel.closeFrom ? .close : .route }

    var body: some View {
        let layout = layout, groups = groups, vis = vis
        let shown = shownCards(vis)
        let boxes = vis.boxes
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3)
                        .onChanged { v in
                            let s = panStart ?? offset
                            panStart = s
                            offset = CGSize(width: s.width + v.translation.width, height: s.height + v.translation.height)
                        }
                        .onEnded { _ in panStart = nil })
                    .onTapGesture { selected = nil }
                Canvas { ctx, _ in drawEdges(ctx, layout, shown, vis, groups) }.allowsHitTesting(false)
                // cards sit at their canvas spot but keep their text size: only the frame follows the zoom
                ZStack(alignment: .topLeading) {
                    ForEach(route.nodes.filter { shown.contains($0.id) }, id: \.id) { n in
                        if let r = layout.nodes[n.id] {
                            let f = frame(n.kind, r)
                            card(n, f.size).overlay(alignment: .leading) { if n.kind != "gate", let c = phaseColor(groups.phaseOf[n.id]) { stripe(c) } }
                                .frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY)
                                .onTapGesture(count: 2) { if n.kind != "ev" { openChat(n.id) } }
                                .onTapGesture { selected = selected == n.id ? nil : n.id }
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                    ForEach(boxes) { b in
                        let f = boxFrame(b, layout, groups)
                        box(b, f.minX, f.width).frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY)
                            .onTapGesture(count: 2) { if let a = b.anchor { openChat(a) } else { split(b, layout, groups) } }
                            .onTapGesture { split(b, layout, groups) }
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    ForEach(notes.filter { boxes.isEmpty || $0.pinned }) { n in
                        if let r = noteRect(n, layout) { let f = frame("note", r); note(n).frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY) }
                    }
                }
                .frame(width: 1, height: 1, alignment: .topLeading)
                Canvas { ctx, _ in drawStrings(ctx, layout, shown, vis, groups) }.allowsHitTesting(false)
                hud(layout).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
            }
            .animation(.easeInOut(duration: 0.25), value: vis)
            .coordinateSpace(.named("canvas"))
            .clipped()
            .onContinuousHover { if case .active(let p) = $0 { hover = p } else { hover = nil } }
            .gesture(MagnifyGesture()
                .onChanged { v in zoom(by: v.magnification / lastMagnification, at: v.startLocation); lastMagnification = v.magnification }
                .onEnded { v in
                    lastMagnification = 1
                    if let s = selected, v.magnification > 1, scale >= ZoomLevel.chatFrom { openChat(s) }
                })
            .onAppear {
                size = geo.size
                if let f = focus, layout.nodes[f] != nil { selected = f; center(layout) } else { fit(layout) }
                scroll.install { e in
                    guard let p = hover else { return false }
                    if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control) { zoom(by: exp(e.scrollingDeltaY * 0.01), at: p) }
                    else { offset = CGSize(width: offset.width + e.scrollingDeltaX, height: offset.height + e.scrollingDeltaY) }
                    return true
                }
                Swipe.paused = true
            }
            .onDisappear { scroll.remove(); Swipe.paused = false }
            .onChange(of: geo.size) { _, s in size = s }
        }
        .background(skin.ink.stage)
        .background {
            Button("") { selected = nil }.keyboardShortcut(.cancelAction).opacity(0).allowsHitTesting(false)
            Button("") { openChat(selected) }.keyboardShortcut(.downArrow, modifiers: .command).opacity(0).allowsHitTesting(false)
        }
    }

    // MARK: what shows

    private func frame(_ kind: String, _ canvas: CGRect) -> CGRect {
        // merged away from the cards, a pinned note shrinks to its title
        CGRect(origin: screen(canvas.origin), size: kind == "note" && !vis.boxes.isEmpty ? CGSize(width: 200, height: 44) : RouteLayout.frame(of: kind, scale: scale))
    }

    /// The cards that show: those of turns not merged, and at close the evidence of the selected leg.
    private func shownCards(_ vis: RouteGroups.Visible) -> Set<String> {
        let hanging = Dictionary(route.edges.filter { $0.kind == "evidence" }.map { ($0.to, $0.from) }, uniquingKeysWith: { a, _ in a })
        return Set(route.nodes.filter { n in
            guard vis.cards.contains(n.id) else { return false }
            if let leg = hanging[n.id] { return level == .close && selected == leg }
            return true
        }.map(\.id))
    }

    private func noteRect(_ n: Note, _ layout: RouteLayout) -> CGRect? {
        guard var r = layout.notes[n.id] else { return nil }
        if let d = dragged, d.id == n.id { r.origin.x += d.by.width / scale; r.origin.y += d.by.height / scale }
        return r
    }

    // MARK: boxes

    /// A merged box: its label at the card text size, and the phase as a small tag.
    private func boxFrame(_ b: RouteGroups.Box, _ layout: RouteLayout, _ groups: RouteGroups) -> CGRect {
        let r = groups.rect(b, in: layout), sz = groups.size(b, layout: layout, scale: scale), c = screen(CGPoint(x: r.midX, y: r.midY))
        return CGRect(x: c.x - sz.width / 2, y: c.y - sz.height / 2, width: sz.width, height: sz.height)
    }

    private func phaseColor(_ phase: String?) -> Color? {
        phase.flatMap { RouteGroups.phaseOrder.firstIndex(of: $0) }.map { skin.ink.phases[$0] }
    }

    /// One shape per level: a turn is a light outline with its phase's stripe, a phase a large soft fill of its
    /// colour with the name on top, the session a wide plain frame.
    private func box(_ b: RouteGroups.Box, _ left: CGFloat, _ width: CGFloat) -> some View {
        let ink = skin.ink, color = phaseColor(b.phase)
        // the label stays in view while the box runs off the left edge
        let slide = max(0, min(-left, width - RouteGroups.need(of: b).width))
        let shape = RoundedRectangle(cornerRadius: skin.r(b.level == 1 ? 10 : b.level == 2 ? 22 : 6))
        return VStack(alignment: .leading, spacing: 2) {
            if let t = b.tag {
                HStack(spacing: 5) {
                    Circle().fill(color ?? ink.muted).frame(width: 8, height: 8)
                    Text(t).font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(ink.muted)
                }
            }
            Text(b.label).font(skin.font(.title, b.level == 1 ? 15 : 16, b.level == 1 ? .semibold : .black)).lineLimit(3).foregroundColor(ink.ink)
        }
        .padding(.leading, slide).padding(.horizontal, b.level == 1 ? 16 : 10).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(b.level == 2 ? (color ?? ink.muted).opacity(0.16) : ink.ink.opacity(b.level == 1 ? 0.04 : 0)))
        .overlay(alignment: .leading) { if b.level == 1, let c = color { stripe(c) } }
        .overlay(shape.strokeBorder(b.level == 2 ? (color ?? ink.muted).opacity(0.55) : ink.ink.opacity(b.level == 3 ? 0.4 : 0.25), lineWidth: b.level == 3 ? 1.5 : 1))
    }

    private func stripe(_ c: Color) -> some View { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 4).padding(.vertical, 6).padding(.leading, 4) }

    /// Zooms in on a merged box until it splits into the level below, keeping the box centred.
    private func split(_ b: RouteGroups.Box, _ layout: RouteLayout, _ groups: RouteGroups) {
        let r = groups.rect(b, in: layout), s = groups.scaleToSplit(b, layout: layout, from: scale)
        withAnimation(.easeInOut(duration: 0.3)) {
            scale = s
            offset = CGSize(width: size.width / 2 - r.midX * s, height: size.height / 2 - r.midY * s)
        }
    }

    // MARK: cards

    /// Text is the same size at every zoom; a card too small for more shows less (`lines`), never smaller text.
    private func lines(_ h: CGFloat, _ taken: CGFloat = 20) -> Int { max(1, Int((h - taken) / 16)) }

    @ViewBuilder private func card(_ n: RouteGraph.Node, _ f: CGSize) -> some View {
        let sel = selected == n.id
        let ink = skin.ink
        switch n.kind {
        case "gate":
            Text(n.text ?? "").font(skin.font(.label, 12, .heavy)).lineLimit(1).foregroundColor(ink.shade).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Capsule().fill(ink.ink))
                .overlay(Capsule().stroke(ink.primary, lineWidth: sel ? 2 : 0))
        case "steer":
            Text(n.text ?? "").font(skin.font(.body, 12)).lineLimit(lines(f.height)).foregroundColor(ink.ink).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: skin.r(5)).fill(ink.xp.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: skin.r(5)).stroke(sel ? ink.primary : ink.xp, lineWidth: sel ? 2 : 1))
        case "leg": leg(n, sel, f.height)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n.ev == "ok" ? "✓" : n.ev == "found" ? "!" : "?").font(skin.font(.label, 12, .heavy))
                    .foregroundColor(n.ev == "ok" ? ink.good : n.ev == "found" ? ink.warn : ink.muted)
                Text(n.text ?? "").font(skin.font(.body, 12)).lineLimit(lines(f.height, 14)).foregroundColor(ink.ink)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: skin.r(4)).fill(ink.ink.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: skin.r(4)).stroke(ink.ink.opacity(0.2)))
        }
    }

    /// One shape at every zoom: the headline first; the route adds the tag and the count, close adds the rows.
    private func leg(_ n: RouteGraph.Node, _ sel: Bool, _ h: CGFloat) -> some View {
        let ink = skin.ink
        let unasked = route.edges.contains { $0.kind == "unasked" && $0.to == n.id }
        let shape = RoundedRectangle(cornerRadius: skin.r(5))
        let rows = level == .close && sel ? Array((n.changes ?? []).prefix(ChangeCard.maxRows).enumerated()) : []
        return VStack(alignment: .leading, spacing: 4) {
            Text(n.headline ?? "Claude worked").font(skin.font(.title, 15, .black)).lineLimit(lines(h - CGFloat(rows.count) * 18, 14))
            if level != .far {
                if unasked && h >= 64 { Text("Not asked for").font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(ink.warn) }
                if rows.isEmpty, let c = n.changes, !c.isEmpty, h >= 84 {
                    Text("\(c.count) change\(c.count == 1 ? "" : "s")").font(skin.font(.body, 12)).foregroundColor(ink.muted)
                }
            }
            ForEach(rows, id: \.offset) { _, c in
                HStack(spacing: 6) {
                    Text(c.text).font(skin.font(.body, 12)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(c.status).font(skin.font(.label, 11, .heavy)).foregroundColor(c.unasked || c.found ? ink.warn : ink.good).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundColor(ink.ink).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(ink.ink.opacity(0.08)))
        .overlay(shape.strokeBorder(sel ? ink.primary : unasked ? ink.warn : ink.ink.opacity(0.3),
                                    style: StrokeStyle(lineWidth: sel ? 2 : 1, dash: unasked && !sel ? [5, 3] : [])))
    }

    private func note(_ n: Note) -> some View {
        let ink = skin.ink
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 4) {
                Text(n.title.isEmpty ? "New note" : n.title).font(skin.font(.title, 14, .black)).lineLimit(vis.boxes.isEmpty ? 2 : 3)
                Spacer(minLength: 0)
                if n.pinned { Circle().fill(ink.danger).frame(width: 8, height: 8).padding(.top, 4) }
            }
            if vis.boxes.isEmpty {
                ForEach(Array(n.lines.prefix(3).enumerated()), id: \.offset) { _, l in
                    Text("\(l.glyph) \(l.text)").font(skin.font(.body, 12)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundColor(ink.postitInk).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: skin.r(4)).fill(ink.postit)
            .overlay(RoundedRectangle(cornerRadius: skin.r(4)).strokeBorder(ink.postitInk.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: n.suggested ? [4, 3] : []))))
        .opacity(n.away ? 0.4 : n.suggested ? 0.65 : 1)
        .onTapGesture { open = n.id }
        .popover(isPresented: Binding(get: { open == n.id }, set: { if !$0 && open == n.id { open = nil } })) { post(n) }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("canvas"))
            .onChanged { dragged = (n.id, $0.translation) }
            .onEnded { v in
                let r = RouteLayout(route, notes: notes).notes[n.id] ?? .zero
                dragged = nil
                act("note.update", NoteArgs(id: n.id, x: r.minX + v.translation.width / scale, y: r.minY + v.translation.height / scale))
            })
    }

    // MARK: edges and string

    private func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + offset.width, y: p.y * scale + offset.height) }

    private func nodeFrame(_ id: String, _ layout: RouteLayout) -> CGRect? {
        guard let r = layout.nodes[id], let k = route.nodes.first(where: { $0.id == id })?.kind else { return nil }
        return frame(k, r)
    }

    private func drawEdges(_ ctx: GraphicsContext, _ layout: RouteLayout, _ shown: Set<String>, _ vis: RouteGroups.Visible, _ groups: RouteGroups) {
        let ink = skin.ink
        func flow(_ a: CGRect, _ b: CGRect, _ style: StrokeStyle, _ color: Color) {
            let s = CGPoint(x: a.maxX, y: a.midY), t = CGPoint(x: b.minX, y: b.midY), dx = (t.x - s.x) / 2
            var p = Path()
            p.move(to: s)
            p.addCurve(to: t, control1: CGPoint(x: s.x + dx, y: s.y), control2: CGPoint(x: t.x - dx, y: t.y))
            ctx.stroke(p, with: .color(color), style: style)
        }
        // along the route, a box joins its neighbour (a box or the cards of an unmerged turn)
        var units: [(CGRect, CGRect, Bool, String, String?)] = []
        for t in groups.boxes(at: 1) {
            if vis.cards.contains(where: t.members.contains) {
                let fs = t.members.filter { shown.contains($0) }.compactMap { nodeFrame($0, layout) }
                if let l = fs.min(by: { $0.minX < $1.minX }), let r = fs.max(by: { $0.maxX < $1.maxX }) { units.append((l, r, false, t.id, t.phase)) }
            } else if let b = vis.boxes.first(where: { Set(t.members).isSubset(of: $0.members) }), units.last?.3 != b.id {
                let f = boxFrame(b, layout, groups)
                units.append((f, f, true, b.id, b.phase))
            }
        }
        for (a, b) in zip(units, units.dropFirst()) where a.2 || b.2 { flow(a.1, b.0, StrokeStyle(lineWidth: 2.5), phaseColor(a.4) ?? ink.ink.opacity(0.5)) }
        for e in route.edges {
            guard shown.contains(e.from), shown.contains(e.to), let a = nodeFrame(e.from, layout), let b = nodeFrame(e.to, layout) else { continue }
            if e.kind == "evidence" {
                var p = Path()
                p.move(to: CGPoint(x: a.minX + 12, y: a.maxY))
                p.addLine(to: CGPoint(x: a.minX + 12, y: b.midY))
                p.addLine(to: CGPoint(x: b.minX, y: b.midY))
                ctx.stroke(p, with: .color(ink.muted), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            } else {
                flow(a, b, StrokeStyle(lineWidth: 2, dash: e.kind == "unasked" ? [6, 4] : []), e.kind == "unasked" ? ink.warn : phaseColor(groups.phaseOf[e.from]) ?? ink.ink.opacity(0.7))
            }
        }
    }

    /// A red string from a note to what shows of the node a line of it points at: the card, the box that merged it,
    /// or the leg whose evidence is hidden.
    private func drawStrings(_ ctx: GraphicsContext, _ layout: RouteLayout, _ shown: Set<String>, _ vis: RouteGroups.Visible, _ groups: RouteGroups) {
        let parent = Dictionary(route.edges.filter { $0.kind == "evidence" }.map { ($0.to, $0.from) }, uniquingKeysWith: { a, _ in a })
        for n in notes {
            guard let r = noteRect(n, layout) else { continue }
            let from = frame("note", r)
            for l in n.lines {
                guard let ev = l.ev else { continue }
                let target: CGRect? = shown.contains(ev) ? nodeFrame(ev, layout)
                    : vis.boxes.first { $0.members.contains(ev) }.map { boxFrame($0, layout, groups) }
                    ?? parent[ev].flatMap { shown.contains($0) ? nodeFrame($0, layout) : nil }
                guard let t = target else { continue }
                var p = Path()
                p.move(to: CGPoint(x: from.minX + 10, y: from.minY + 8))
                p.addLine(to: CGPoint(x: min(max(from.minX + 10, t.minX), t.maxX), y: min(max(from.minY + 8, t.minY), t.maxY)))
                ctx.stroke(p, with: .color(skin.ink.danger), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
    }

    // MARK: view

    private func hud(_ layout: RouteLayout) -> some View {
        HStack(spacing: 2) {
            if let s = selected, shownCards(vis).contains(s), route.nodes.first(where: { $0.id == s })?.kind != "ev" {
                hudButton("Open chat here") { openChat(s) }.padding(.horizontal, 6)
            }
            hudButton("−") { zoom(by: 1 / 1.25, at: CGPoint(x: size.width / 2, y: size.height / 2)) }
            Text("\(Int(scale * 100))%").font(skin.font(.code, 10, .heavy)).frame(width: 40)
            hudButton("+") { zoom(by: 1.25, at: CGPoint(x: size.width / 2, y: size.height / 2)) }
            hudButton("Fit") { fit(layout) }
            hudButton("0") { center(layout) }.help("100%, centred on the selection or the end of the route")
        }
        .padding(4).foregroundColor(skin.ink.ink)
        .background(Capsule().fill(skin.ink.shade).overlay(Capsule().stroke(skin.ink.ink.opacity(0.2))))
    }

    private func hudButton(_ s: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(s).font(skin.font(.label, 11, .heavy)).frame(minWidth: 26).padding(.vertical, 4) }.buttonStyle(.plain)
    }

    private func zoom(by f: Double, at p: CGPoint) {
        let new = min(3, max(groups.minScale(layout: layout), scale * f)), k = new / scale
        offset = CGSize(width: p.x - (p.x - offset.width) * k, height: p.y - (p.y - offset.height) * k)
        scale = new
    }

    /// Everything that shows at the current scale: cards and boxes, and the notes.
    private func contentFrame(_ layout: RouteLayout) -> CGRect {
        let groups = groups, vis = vis
        let items = shownCards(vis).compactMap { nodeFrame($0, layout) } + vis.boxes.map { boxFrame($0, layout, groups) }
        let pinned = notes.filter { vis.boxes.isEmpty || $0.pinned }.compactMap { noteRect($0, layout) }.map { frame("note", $0) }
        return (items + pinned).reduce(CGRect.null) { $0.union($1) }
    }

    /// Everything in view with a margin: shrinks until the boxes of the level that then shows, and the notes, fit.
    private func fit(_ layout: RouteLayout) {
        guard layout.bounds.width > 0, size.width > 0 else { return }
        let low = groups.minScale(layout: layout)
        var s = min(3, max(low, min(size.width / layout.bounds.width, size.height / layout.bounds.height)))
        for _ in 0..<12 {
            scale = s
            let r = contentFrame(layout)
            offset = CGSize(width: size.width / 2 - r.midX + offset.width, height: size.height / 2 - r.midY + offset.height)
            let c = contentFrame(layout)
            if c.width <= size.width - 64 && c.height <= size.height - 64 || s <= low { break }
            s = max(low, s * 0.92)
        }
    }

    /// 100%, centred on the selected card, else on the newest end of the route.
    private func center(_ layout: RouteLayout) {
        scale = 1
        if let id = selected, let r = layout.nodes[id], let f = nodeFrame(id, layout) {
            offset = CGSize(width: size.width / 2 - r.minX - f.width / 2, height: size.height / 2 - r.minY - f.height / 2)
        } else {
            let end = layout.nodes.values.map(\.maxX).max() ?? 0, top = layout.nodes.values.map(\.minY).min() ?? 0
            offset = CGSize(width: min(40, size.width - 40 - end), height: 60 - top)
        }
    }
}

/// A scroll-wheel monitor that lives while the canvas shows; `handle` returns true when it used the event.
@MainActor
final class ScrollTap {
    private var monitor: Any?

    func install(_ handle: @escaping @MainActor (NSEvent) -> Bool) {
        remove()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            MainActor.assumeIsolated { handle(e) } ? nil : e
        }
    }

    func remove() { if let m = monitor { NSEvent.removeMonitor(m) }; monitor = nil }
}
