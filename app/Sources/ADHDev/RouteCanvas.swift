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
    /// Starts a branch at a turn; opens a branch's chat.
    let branch: (Int) -> Void
    let openBranch: (String) -> Void
    /// The end-of-block replay: the cards lit so far (the rest dim; nil is no replay), and the cards the canvas fits to.
    var lit: Set<String>?
    var fitTo: [String] = []
    @State private var scale = 1.0
    @State private var offset = CGSize.zero
    @State private var size = CGSize.zero
    @State private var selected: String?
    /// A selected box (turn, phase or session): it shows in full, in place.
    @State private var selectedBox: String?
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
                    .onTapGesture { selected = nil; selectedBox = nil }
                Canvas { ctx, _ in drawEdges(ctx, layout, shown, vis, groups) }.allowsHitTesting(false)
                // cards sit at their canvas spot but keep their text size: only the frame follows the zoom
                ZStack(alignment: .topLeading) {
                    ForEach(route.nodes.filter { shown.contains($0.id) }, id: \.id) { n in
                        if layout.nodes[n.id] != nil, let f = nodeFrame(n.id, layout) {
                            card(n, f.size, expanded: false).overlay(alignment: .leading) { if n.kind != "gate", let c = phaseColor(groups.phaseOf[n.id]) { stripe(c) } }
                                .opacity(n.inherited == true ? 0.45 : dim(lit?.contains(n.id)))
                                .frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY)
                                .onTapGesture(count: 2) { if n.kind != "ev" { openChat(n.id) } }
                                .onTapGesture { selected = selected == n.id ? nil : n.id; selectedBox = nil }
                                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                    ForEach(boxes) { b in
                        let f = boxFrame(b, layout, groups)
                        box(b, groups.detail(b, layout: layout, scale: scale), selectedBox == b.id).frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY)
                            .opacity(dim(lit.map { l in b.members.contains { l.contains($0) } }))
                            .onTapGesture(count: 2) { if let a = b.anchor { openChat(a) } else { split(b, layout, groups) } }
                            .onTapGesture { pick(box: b) }
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    ForEach(branchFrames(layout, groups, vis, shown), id: \.node.id) { b in
                        branchCard(b.node, selected == b.node.id).frame(width: b.card.width, height: b.card.height).offset(x: b.card.minX, y: b.card.minY)
                            .onTapGesture(count: 2) { if let k = b.node.key { openBranch(k) } }
                            .onTapGesture { selected = selected == b.node.id ? nil : b.node.id; selectedBox = nil }
                    }
                    ForEach(notes.filter { boxes.isEmpty || $0.pinned }) { n in
                        if let r = noteRect(n, layout) { let f = frame("note", r); note(n).frame(width: f.width, height: f.height).offset(x: f.minX, y: f.minY) }
                    }
                    expandedView(layout, groups, vis, shown)
                }
                .frame(width: 1, height: 1, alignment: .topLeading)
                Canvas { ctx, _ in drawStrings(ctx, layout, shown, vis, groups) }.allowsHitTesting(false)
                hud(layout).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
            }
            .animation(.easeInOut(duration: 0.25), value: vis)
            .animation(.easeOut(duration: 0.2), value: lit)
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
                if !fitTo.isEmpty { fit(layout, only: Set(fitTo)) }
                else if let f = focus, layout.nodes[f] != nil { selected = f; center(layout) } else { fit(layout) }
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
            Button("") { selected = nil; selectedBox = nil }.keyboardShortcut(.cancelAction).opacity(0).allowsHitTesting(false)
            Button("") { openChat(selected ?? selectedBox.flatMap { id in groups.boxes.first { $0.id == id }?.anchor }) }.keyboardShortcut(.downArrow, modifiers: .command).opacity(0).allowsHitTesting(false)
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
    private func box(_ b: RouteGroups.Box, _ fit: RouteDetail.Fit, _ sel: Bool) -> some View {
        let ink = skin.ink, color = phaseColor(b.phase)
        let shape = RoundedRectangle(cornerRadius: skin.r(b.level == 1 ? 10 : b.level == 2 ? 22 : 6))
        return VStack(alignment: .leading, spacing: 2) {
            if let t = b.tag {
                HStack(spacing: 5) {
                    Circle().fill(color ?? ink.muted).frame(width: 8, height: 8)
                    Text(t).font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(ink.muted)
                }
            }
            Text(b.label).font(skin.font(.title, b.level == 1 ? 15 : 16, b.level == 1 ? .semibold : .black)).lineLimit(3).foregroundColor(ink.ink)
            if !fit.shown.isEmpty || fit.more > 0 { list(fit).padding(.top, RouteDetail.listGap) }
        }
        .padding(.horizontal, b.level == 1 ? 16 : 10).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipShape(shape)
        .background(shape.fill(b.level == 2 ? (color ?? ink.muted).opacity(0.16) : ink.ink.opacity(b.level == 1 ? 0.04 : 0)))
        .overlay(alignment: .leading) { if b.level == 1, let c = color { stripe(c) } }
        .overlay(shape.strokeBorder(sel ? ink.primary : b.level == 2 ? (color ?? ink.muted).opacity(0.55) : ink.ink.opacity(b.level == 3 ? 0.4 : 0.25), lineWidth: sel ? 2 : b.level == 3 ? 1.5 : 1))
    }

    /// The lines a box or card shows, then how many it left out.
    private func list(_ f: RouteDetail.Fit) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(f.shown.enumerated()), id: \.offset) { _, l in line(l) }
            if f.more > 0 { Text("+ \(f.more) more").font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.muted).frame(height: RouteDetail.lineHeight) }
        }
    }

    @ViewBuilder private func line(_ l: RouteDetail.Line) -> some View {
        let ink = skin.ink
        switch l.kind {
        case .row:
            HStack(spacing: 6) {
                Text(l.text).font(skin.font(.body, 12)).lineLimit(1)
                Spacer(minLength: 4)
                if l.tag != .none { Text(l.tag == .notAsked ? "not asked for" : "found").font(skin.font(.label, 10, .heavy)).textCase(skin.caps).foregroundColor(ink.warn).lineLimit(1) }
                Text(l.status).font(skin.font(.label, 11, .heavy)).foregroundColor(l.tone == .ok ? ink.good : ink.warn).lineLimit(1)
            }.frame(height: l.height)
        case .evidence:
            HStack(spacing: 6) {
                Text(l.glyph).font(skin.font(.label, 11, .heavy)).foregroundColor(l.glyph == "✓" ? ink.good : l.glyph == "!" ? ink.warn : ink.muted)
                Text(l.text).font(skin.font(.body, 12)).foregroundColor(ink.muted).lineLimit(1)
            }.frame(height: l.height, alignment: .leading)
        case .turn:
            Text("\(l.glyph) \(l.text)").font(skin.font(.body, 12)).lineLimit(1).frame(height: l.height, alignment: .leading)
        case .count:
            Text(l.text).font(skin.font(.label, 11, .heavy)).foregroundColor(ink.muted).lineLimit(1).frame(height: l.height, alignment: .leading)
        }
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

    @ViewBuilder private func card(_ n: RouteGraph.Node, _ f: CGSize, expanded: Bool) -> some View {
        let sel = selected == n.id
        let ink = skin.ink
        switch n.kind {
        case "gate":
            Text(n.text ?? "").font(skin.font(.label, 12, .heavy)).lineLimit(1).foregroundColor(ink.shade).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Capsule().fill(ink.ink))
                .overlay(Capsule().stroke(ink.primary, lineWidth: sel ? 2 : 0))
        case "steer":
            Text(n.text ?? "").font(skin.font(.body, 12)).lineLimit(expanded ? nil : lines(f.height)).foregroundColor(ink.ink).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: skin.r(5)).fill(ink.xp.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: skin.r(5)).stroke(sel ? ink.primary : ink.xp, lineWidth: sel ? 2 : 1))
        case "leg": leg(n, sel, f, expanded: expanded)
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

    /// One shape at every zoom: the headline, then as many rows and checks as the card has room for.
    private func leg(_ n: RouteGraph.Node, _ sel: Bool, _ f: CGSize, expanded: Bool) -> some View {
        let ink = skin.ink
        let unasked = route.edges.contains { $0.kind == "unasked" && $0.to == n.id }
        let shape = RoundedRectangle(cornerRadius: skin.r(5))
        let p = legPlan(n, width: f.width, height: expanded ? nil : f.height)
        return VStack(alignment: .leading, spacing: 0) {
            Text(n.headline ?? "Claude worked").font(skin.font(.title, 15, .black)).lineLimit(p.headlineLines)
            if p.tag { Text("Not asked for").font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(ink.warn).frame(height: 14) }
            if !p.fit.shown.isEmpty || p.fit.more > 0 { list(p.fit).padding(.top, RouteDetail.listGap) }
            Spacer(minLength: 0)
        }
        .foregroundColor(ink.ink).padding(RouteDetail.cardPad).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipShape(shape)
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
        guard let r = layout.nodes[id], let n = route.nodes.first(where: { $0.id == id }) else { return nil }
        let k = n.kind
        var f = cardFrame(n, r)
        // the checks of the selected leg at close sit right under it, below its expanded card
        if k == "ev", level == .close, let leg = route.edges.first(where: { $0.kind == "evidence" && $0.to == id })?.from, leg == selected,
           let lf = expandedFrame(leg, layout) {
            let mine = route.edges.filter { $0.kind == "evidence" && $0.from == leg }.firstIndex { $0.to == id } ?? 0
            f = CGRect(x: lf.minX + 24, y: lf.maxY + 10 + CGFloat(mine) * (f.height + 6), width: min(f.width, lf.width - 24), height: f.height)
        }
        return f
    }

    /// A card's frame: a leg is never taller than what it lists, so no card stands empty.
    private func cardFrame(_ n: RouteGraph.Node, _ r: CGRect) -> CGRect {
        var f = frame(n.kind, r)
        if n.kind == "leg" { f.size.height = max(RouteLayout.minSize(of: "leg").height * 0.72, min(f.height, legPlan(n, width: f.width, height: nil).full)) }
        return f
    }

    /// A selected card in full: a leg with all its rows (and checks, when they are not their own cards), a steer
    /// with all its text. It grows down from where the card is, never smaller than the card.
    private func expandedFrame(_ id: String, _ layout: RouteLayout) -> CGRect? {
        guard let n = route.nodes.first(where: { $0.id == id }), let r = layout.nodes[id] else { return nil }
        let f = cardFrame(n, r), w = max(f.width, 260)
        switch n.kind {
        case "leg": return CGRect(x: f.minX, y: f.minY, width: w, height: max(f.height, legPlan(n, width: w, height: nil).full))
        case "steer": return CGRect(x: f.minX, y: f.minY, width: w, height: max(f.height, CGFloat(RouteDetail.wrapped(n.text ?? "", width: w - 16, limit: 12)) * 16 + 16))
        default: return nil
        }
    }

    private func legPlan(_ n: RouteGraph.Node, width: Double, height: Double?) -> RouteDetail.CardPlan {
        let unasked = route.edges.contains { $0.kind == "unasked" && $0.to == n.id }
        let cards = level == .close && selected == n.id
        let ev = cards ? [] : route.edges.filter { $0.kind == "evidence" && $0.from == n.id }.compactMap { e in route.nodes.first { $0.id == e.to } }
        return RouteDetail.plan(headline: n.headline ?? "Claude worked", unasked: unasked, lines: RouteDetail.lines(leg: n, evidence: ev), width: width, height: height)
    }

    private func pick(box b: RouteGroups.Box) {
        selectedBox = selectedBox == b.id ? nil : b.id
        selected = nil
    }

    /// The selected card or box in full, above its neighbours.
    @ViewBuilder private func expandedView(_ layout: RouteLayout, _ groups: RouteGroups, _ vis: RouteGroups.Visible, _ shown: Set<String>) -> some View {
        if let id = selected, shown.contains(id), let n = route.nodes.first(where: { $0.id == id }), let r = expandedFrame(id, layout) {
            card(n, r.size, expanded: true)
                .background(RoundedRectangle(cornerRadius: skin.r(5)).fill(skin.ink.stage))
                .shadow(color: skin.ink.ink.opacity(0.3), radius: 14, y: 5)
                .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                .onTapGesture(count: 2) { openChat(id) }
                .onTapGesture { selected = nil }
                .transition(.opacity)
        } else if let id = selectedBox, let b = vis.boxes.first(where: { $0.id == id }) {
            let f = boxFrame(b, layout, groups), sz = groups.expanded(b, width: f.width)
            let all = RouteDetail.Fit(shown: groups.details[b.id] ?? [], more: 0)
            box(b, all, true)
                .background(RoundedRectangle(cornerRadius: skin.r(b.level == 1 ? 10 : b.level == 2 ? 22 : 6)).fill(skin.ink.stage))
                .shadow(color: skin.ink.ink.opacity(0.3), radius: 14, y: 5)
                .frame(width: sz.width, height: max(f.height, sz.height)).offset(x: f.minX, y: f.minY)
                .onTapGesture(count: 2) { if let a = b.anchor { openChat(a) } else { split(b, layout, groups) } }
                .onTapGesture { pick(box: b) }
                .transition(.opacity)
        }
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
            guard shown.contains(e.from), shown.contains(e.to), var a = nodeFrame(e.from, layout), let b = nodeFrame(e.to, layout) else { continue }
            if e.from == selected, let x = expandedFrame(e.from, layout) { a = x }
            if e.kind == "evidence" {
                var p = Path()
                p.move(to: CGPoint(x: a.minX + 12, y: a.maxY))
                p.addLine(to: CGPoint(x: a.minX + 12, y: b.midY))
                p.addLine(to: CGPoint(x: b.minX, y: b.midY))
                ctx.stroke(p, with: .color(ink.muted), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            } else {
                flow(a, b, StrokeStyle(lineWidth: 2, dash: e.kind == "unasked" || e.kind == "branch" ? [6, 4] : []),
                     e.kind == "unasked" ? ink.warn : e.kind == "branch" ? ink.xp : phaseColor(groups.phaseOf[e.from]) ?? ink.ink.opacity(0.7))
            }
        }
        // a branch hangs off what shows of its branch point: a dashed line down to its box
        for b in branchFrames(layout, groups, vis, shown) {
            let s = CGPoint(x: b.from.midX, y: b.from.maxY), t = CGPoint(x: b.card.minX + 24, y: b.card.minY), dy = (t.y - s.y) / 2
            var p = Path()
            p.move(to: s)
            p.addCurve(to: t, control1: CGPoint(x: s.x, y: s.y + dy), control2: CGPoint(x: t.x, y: t.y - dy))
            ctx.stroke(p, with: .color(ink.xp), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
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
            if let s = selected, let k = route.nodes.first(where: { $0.id == s && $0.kind == "branch" })?.key {
                hudButton("Open branch") { openBranch(k) }.padding(.horizontal, 6)
            } else if let s = selected, shownCards(vis).contains(s), route.nodes.first(where: { $0.id == s })?.kind != "ev" {
                hudButton("Open chat here") { openChat(s) }.padding(.horizontal, 6)
                branchButton(s)
            } else if let id = selectedBox, let a = groups.boxes.first(where: { $0.id == id })?.anchor {
                hudButton("Open chat here") { openChat(a) }.padding(.horizontal, 6)
                branchButton(a)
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

    /// Branching starts from a step of this session's own, not one inherited from its parent.
    @ViewBuilder private func branchButton(_ node: String) -> some View {
        if let n = route.nodes.first(where: { $0.id == node }), n.inherited != true, let t = n.turn {
            hudButton("Branch from here") { branch(t) }.padding(.horizontal, 6)
        }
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
    private func contentFrame(_ layout: RouteLayout, only: Set<String>? = nil) -> CGRect {
        let groups = groups, vis = vis
        if let only {
            let cards = shownCards(vis).filter(only.contains).compactMap { nodeFrame($0, layout) }
            return (cards + vis.boxes.filter { $0.members.contains(where: only.contains) }.map { boxFrame($0, layout, groups) }).reduce(.null) { $0.union($1) }
        }
        let base = baseFrames(layout, groups, vis, shownCards(vis))
        return (base + branchFrames(layout, groups, vis, shownCards(vis)).map(\.card)).reduce(CGRect.null) { $0.union($1) }
    }

    /// The cards, boxes and notes that show: what branches must stay clear of.
    private func baseFrames(_ layout: RouteLayout, _ groups: RouteGroups, _ vis: RouteGroups.Visible, _ shown: Set<String>) -> [CGRect] {
        let items = shown.compactMap { nodeFrame($0, layout) } + vis.boxes.map { boxFrame($0, layout, groups) }
        return items + notes.filter { vis.boxes.isEmpty || $0.pinned }.compactMap { noteRect($0, layout) }.map { frame("note", $0) }
    }

    /// Each branch's box under what shows of its branch point: the card, or the box it merged into.
    private func branchFrames(_ layout: RouteLayout, _ groups: RouteGroups, _ vis: RouteGroups.Visible, _ shown: Set<String>) -> [(node: RouteGraph.Node, from: CGRect, card: CGRect)] {
        var items: [(id: String, anchor: CGRect, size: CGSize)] = []
        var at: [String: CGRect] = [:]
        let branches = route.nodes.filter { $0.kind == "branch" }
        for n in branches {
            guard let a = route.edges.first(where: { $0.kind == "branch" && $0.to == n.id })?.from else { continue }
            let f = shown.contains(a) ? nodeFrame(a, layout) : vis.boxes.first { $0.members.contains(a) }.map { boxFrame($0, layout, groups) }
            guard let f else { continue }
            at[n.id] = f
            items.append((n.id, f, RouteBranches.size(n, expanded: selected == n.id)))
        }
        if items.isEmpty { return [] }
        let placed = RouteBranches.place(items, below: baseFrames(layout, groups, vis, shown))
        return branches.compactMap { n in placed[n.id].flatMap { c in at[n.id].map { (n, $0, c) } } }
    }

    /// The dashed "New branch" box: its title, the phase it is in, and its headlines by space.
    private func branchCard(_ n: RouteGraph.Node, _ sel: Bool) -> some View {
        let ink = skin.ink, color = phaseColor(n.phase) ?? ink.xp, shape = RoundedRectangle(cornerRadius: skin.r(10))
        let fit = RouteBranches.detail(n, expanded: sel)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text("New branch").font(skin.font(.label, 11, .heavy)).textCase(skin.caps).foregroundColor(ink.muted)
            }
            Text(n.text ?? "").font(skin.font(.title, 15, .semibold)).lineLimit(3).foregroundColor(ink.ink)
            if !fit.shown.isEmpty || fit.more > 0 { list(fit).padding(.top, RouteDetail.listGap) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(sel ? ink.stage : color.opacity(0.10)))
        .overlay(shape.strokeBorder(sel ? ink.primary : color, style: StrokeStyle(lineWidth: sel ? 2 : 1.5, dash: sel ? [] : [6, 4])))
    }

    /// Everything in view with a margin: shrinks until the boxes of the level that then shows, and the notes, fit.
    /// With `only` (the end-of-block replay) it fits those cards alone, at most 100%, above the banner.
    private func fit(_ layout: RouteLayout, only: Set<String>? = nil) {
        guard layout.bounds.width > 0, size.width > 0 else { return }
        let low = groups.minScale(layout: layout), below = only == nil ? 0 : 110.0
        let rects = (only ?? []).compactMap { layout.nodes[$0] }
        let area = rects.dropFirst().reduce(rects.first ?? layout.bounds) { $0.union($1) }, pad = only == nil ? 0.0 : 64
        var s = min(only == nil ? 3 : 1, max(low, min((size.width - pad) / area.width, (size.height - pad - below) / area.height)))
        for _ in 0..<12 {
            scale = s
            let r = contentFrame(layout, only: only)
            offset = CGSize(width: size.width / 2 - r.midX + offset.width, height: (size.height - below) / 2 - r.midY + offset.height)
            let c = contentFrame(layout, only: only)
            if c.width <= size.width - 64 && c.height <= size.height - 64 - below || s <= low { break }
            s = max(low, s * 0.92)
        }
    }

    /// Opacity of a card or box in the replay: lit, dim, or full outside one.
    private func dim(_ lit: Bool?) -> Double { lit.map { $0 ? 1 : 0.25 } ?? 1 }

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
