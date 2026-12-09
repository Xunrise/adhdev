import ADHDevCore
import SwiftUI

/// The route looked back on, never decided on: what you said, what Claude did, what backs it, and your post-its.
/// Pan by scroll or drag, zoom by pinch or ⌘/⌃ scroll. What shows depends on the zoom (`ZoomLevel`); only the
/// selected card shows detail. Notes can be dragged; the drop is stored with `note.update`.
struct RouteCanvas: View {
    @Environment(\.skin) private var skin
    let route: RouteGraph
    let notes: [Note]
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

    private var level: ZoomLevel { ZoomLevel(scale: scale) }

    var body: some View {
        let layout = RouteLayout(route, notes: notes)
        let shown = visible(layout)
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
                Canvas { ctx, _ in drawEdges(ctx, layout, shown) }.allowsHitTesting(false)
                ZStack(alignment: .topLeading) {
                    ForEach(route.nodes.filter { shown.contains($0.id) }, id: \.id) { n in
                        if let r = layout.nodes[n.id] {
                            card(n).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                                .onTapGesture(count: 2) { if n.kind != "ev" { openChat(n.id) } }
                                .onTapGesture { selected = selected == n.id ? nil : n.id }
                        }
                    }
                    ForEach(notes.filter { level != .far || $0.pinned }) { n in
                        if let r = noteRect(n, layout) { note(n).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY) }
                    }
                }
                .frame(width: 1, height: 1, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading).offset(offset)
                Canvas { ctx, _ in drawStrings(ctx, layout, shown) }.allowsHitTesting(false)
                hud(layout).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12)
            }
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

    /// Far: legs only. Otherwise the spine, and the evidence of the selected leg.
    private func visible(_ layout: RouteLayout) -> Set<String> {
        let hanging = Dictionary(route.edges.filter { $0.kind == "evidence" }.map { ($0.to, $0.from) }, uniquingKeysWith: { a, _ in a })
        return Set(route.nodes.filter { n in
            if level == .far { return n.kind == "leg" }
            if let leg = hanging[n.id] { return selected == leg }
            return true
        }.map(\.id))
    }

    private func noteRect(_ n: Note, _ layout: RouteLayout) -> CGRect? {
        guard var r = layout.notes[n.id] else { return nil }
        if let d = dragged, d.id == n.id { r.origin.x += d.by.width / scale; r.origin.y += d.by.height / scale }
        return r
    }

    // MARK: cards

    @ViewBuilder private func card(_ n: RouteGraph.Node) -> some View {
        let sel = selected == n.id
        let ink = skin.ink
        switch n.kind {
        case "gate":
            Text(n.text ?? "").font(skin.font(.label, 10, .heavy)).lineLimit(1).foregroundColor(ink.shade).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Capsule().fill(ink.ink))
                .overlay(Capsule().stroke(ink.primary, lineWidth: sel ? 2 : 0))
        case "steer":
            Text(n.text ?? "").font(skin.font(.body, 11)).lineLimit(3).foregroundColor(ink.ink).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(ink.xp.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(sel ? ink.primary : ink.xp, lineWidth: sel ? 2 : 1))
        case "leg": leg(n, sel)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n.ev == "ok" ? "✓" : n.ev == "found" ? "!" : "?").font(skin.font(.label, 11, .heavy))
                    .foregroundColor(n.ev == "ok" ? ink.good : n.ev == "found" ? ink.warn : ink.muted)
                Text(n.text ?? "").font(skin.font(.body, 11)).lineLimit(2).foregroundColor(ink.ink)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: skin.r(6)).fill(ink.ink.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: skin.r(6)).stroke(ink.ink.opacity(0.2)))
        }
    }

    @ViewBuilder private func leg(_ n: RouteGraph.Node, _ sel: Bool) -> some View {
        let ink = skin.ink
        let unasked = route.edges.contains { $0.kind == "unasked" && $0.to == n.id }
        let shape = RoundedRectangle(cornerRadius: skin.r(10))
        let head = n.headline ?? "Claude worked"
        Group {
            if level == .far {
                Text(head).font(skin.font(.title, 18, .black)).lineLimit(3).multilineTextAlignment(.center).padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(shape.fill(ink.primary.opacity(0.2)))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(head).font(skin.font(.title, 13, .black)).lineLimit(2)
                    if unasked { Text("Not asked for").font(skin.font(.label, 9, .heavy)).textCase(skin.caps).foregroundColor(ink.warn) }
                    if sel && level == .close {
                        ForEach(Array((n.changes ?? []).prefix(ChangeCard.maxRows).enumerated()), id: \.offset) { _, c in
                            HStack(spacing: 6) {
                                Text(c.text).font(skin.font(.body, 10)).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(c.status).font(skin.font(.label, 9, .heavy)).foregroundColor(c.unasked || c.found ? ink.warn : ink.good).lineLimit(1)
                            }
                        }
                    } else if let c = n.changes, !c.isEmpty {
                        Text("\(c.count) change\(c.count == 1 ? "" : "s")").font(skin.font(.body, 10)).foregroundColor(ink.muted)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundColor(ink.ink).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(shape.fill(ink.ink.opacity(0.08)))
            }
        }
        .overlay(shape.strokeBorder(sel ? ink.primary : unasked ? ink.warn : ink.ink.opacity(0.3),
                                    style: StrokeStyle(lineWidth: sel ? 2 : 1, dash: unasked && !sel ? [5, 3] : [])))
    }

    private func note(_ n: Note) -> some View {
        let ink = skin.ink
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 4) {
                Text(n.title.isEmpty ? "New note" : n.title).font(skin.font(.title, 12, .black)).lineLimit(level == .far ? 3 : 2)
                Spacer(minLength: 0)
                if n.pinned { Circle().fill(ink.danger).frame(width: 7, height: 7).padding(.top, 3) }
            }
            if level != .far {
                ForEach(Array(n.lines.prefix(3).enumerated()), id: \.offset) { _, l in
                    Text("\(l.glyph) \(l.text)").font(skin.font(.body, 10)).lineLimit(1)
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

    private func drawEdges(_ ctx: GraphicsContext, _ layout: RouteLayout, _ shown: Set<String>) {
        let ink = skin.ink
        for e in route.edges {
            guard shown.contains(e.from), shown.contains(e.to), let a = layout.nodes[e.from], let b = layout.nodes[e.to] else { continue }
            var p = Path()
            if e.kind == "evidence" {
                p.move(to: screen(CGPoint(x: a.minX + 12, y: a.maxY)))
                p.addLine(to: screen(CGPoint(x: a.minX + 12, y: b.midY)))
                p.addLine(to: screen(CGPoint(x: b.minX, y: b.midY)))
                ctx.stroke(p, with: .color(ink.muted), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            } else {
                let s = screen(CGPoint(x: a.maxX, y: a.midY)), t = screen(CGPoint(x: b.minX, y: b.midY)), dx = (t.x - s.x) / 2
                p.move(to: s)
                p.addCurve(to: t, control1: CGPoint(x: s.x + dx, y: s.y), control2: CGPoint(x: t.x - dx, y: t.y))
                ctx.stroke(p, with: .color(e.kind == "unasked" ? ink.warn : ink.ink.opacity(0.7)),
                           style: StrokeStyle(lineWidth: 2, dash: e.kind == "unasked" ? [6, 4] : []))
            }
        }
    }

    /// A red string from a note to the node a line of it points at; a hidden node's leg stands in for it.
    private func drawStrings(_ ctx: GraphicsContext, _ layout: RouteLayout, _ shown: Set<String>) {
        guard level != .far else { return }
        let parent = Dictionary(route.edges.filter { $0.kind == "evidence" }.map { ($0.to, $0.from) }, uniquingKeysWith: { a, _ in a })
        for n in notes {
            guard let r = noteRect(n, layout) else { continue }
            for l in n.lines {
                guard let ev = l.ev, let t = layout.nodes[shown.contains(ev) ? ev : parent[ev] ?? ev] else { continue }
                var p = Path()
                p.move(to: screen(CGPoint(x: r.minX + 10, y: r.minY + 8)))
                p.addLine(to: screen(CGPoint(x: t.midX, y: t.midY)))
                ctx.stroke(p, with: .color(skin.ink.danger), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
    }

    // MARK: view

    private func hud(_ layout: RouteLayout) -> some View {
        HStack(spacing: 2) {
            if let s = selected, layout.nodes[s] != nil, route.nodes.first(where: { $0.id == s })?.kind != "ev" {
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
        let new = min(3, max(0.15, scale * f)), k = new / scale
        offset = CGSize(width: p.x - (p.x - offset.width) * k, height: p.y - (p.y - offset.height) * k)
        scale = new
    }

    private func fit(_ layout: RouteLayout) {
        guard layout.bounds.width > 0, size.width > 0 else { return }
        let s = min(3, max(0.15, min(size.width / layout.bounds.width, size.height / layout.bounds.height) * 0.9))
        scale = s
        offset = CGSize(width: size.width / 2 - layout.bounds.midX * s, height: size.height / 2 - layout.bounds.midY * s)
    }

    /// 100%, centred on the selected card, else on the newest end of the route.
    private func center(_ layout: RouteLayout) {
        scale = 1
        if let r = selected.flatMap({ layout.nodes[$0] }) {
            offset = CGSize(width: size.width / 2 - r.midX, height: size.height / 2 - r.midY)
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
