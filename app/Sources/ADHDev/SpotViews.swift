import ADHDevCore
import SwiftUI

/// ⌃Tab: the ticket's pinned slots and recent spots, the code at the selected spot on the right.
struct SpotHUD: View {
    @Environment(SpotStore.self) private var store
    @Environment(WorkspaceStore.self) private var ws

    var body: some View {
        let spots = store.spots
        let recent = spots.cycle
        if let c = store.cycle, c.shown, let here = recent.first {
            let selected = recent.indices.contains(c.index) ? recent[c.index] : here
            ZStack {
                Skin.scrimLight
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            if !spots.pinned.isEmpty {
                                label("PINNED")
                                ForEach(spots.slots.indices, id: \.self) { i in
                                    if let t = spots.target(slot: i) { row(t, spots, key: "⌃\(i + 1)", selected: false, current: t.file == here.file) }
                                }
                                Spacer().frame(height: 6)
                            }
                            label("RECENT IN \((store.ticket ?? "this unit").uppercased())")
                            ForEach(Array(recent.enumerated()), id: \.offset) { i, s in
                                row(s, spots, key: nil, selected: i == c.index, current: i == 0)
                            }
                        }
                        .frame(width: 400, alignment: .topLeading)
                        code(selected)
                    }
                    HStack(spacing: 18) {
                        HStack(spacing: 6) { Text("release"); Kbd("⌃"); Text("to jump") }
                        HStack(spacing: 6) { Kbd("⌃Tab"); Text("flick back") }
                        HStack(spacing: 6) { Kbd("P"); Text(spots.slot(of: selected.file) != nil ? "unpin" : "pin") }
                        HStack(spacing: 6) { Kbd("⌃1–4"); Text("pinned, any time") }
                        HStack(spacing: 6) { Kbd("Esc"); Text("stay") }
                    }
                    .font(Skin.sans(11)).foregroundStyle(Skin.dim)
                }
                .padding(16)
                .background(Skin.hud, in: RoundedRectangle(cornerRadius: Skin.radiusHud))
                .overlay(RoundedRectangle(cornerRadius: Skin.radiusHud).stroke(Skin.hairline, lineWidth: 1))
                .shadow(color: Skin.shadow.opacity(0.6), radius: 40, y: 30)
            }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(Skin.micro).tracking(1).foregroundStyle(Skin.faint).padding(.leading, 8).padding(.bottom, 2)
    }

    private func row(_ s: Spot, _ spots: Spots, key: String?, selected: Bool, current: Bool) -> some View {
        let icon = Skin.fileIcon(s.file)
        return HStack(spacing: 7) {
            if let key { Text(key).font(Skin.mono(10.5)).foregroundStyle(Skin.blue).frame(width: 24, alignment: .leading) }
            Image(systemName: icon.symbol).font(Skin.sans(10.5)).foregroundStyle(icon.tint).frame(width: 14)
            Text((s.file as NSString).lastPathComponent).font(Skin.mono(12)).foregroundStyle(Skin.ink).fixedSize()
            if let f = SpotName.function(s) { Text("› \(f)").font(Skin.mono(11.5)).foregroundStyle(Skin.soft).lineLimit(1) }
            if key == nil, spots.slot(of: s.file) != nil { Image(systemName: "pin.fill").font(Skin.sans(9)).foregroundStyle(Skin.amber) }
            Spacer(minLength: 6)
            Text("L\(s.line)").font(Skin.mono(10.5)).foregroundStyle(Skin.faint)
            Text(current ? "here" : SpotName.ago(s.at)).font(Skin.micro).foregroundStyle(current ? Skin.blue : Skin.dim)
                .frame(width: 64, alignment: .trailing).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(selected ? Skin.cardSelected : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Skin.blue : .clear, lineWidth: 1))
    }

    /// The code around the spot, read from disk.
    // ponytail: read and highlighted on every render of the panel; cache per file when a huge file makes j k lag.
    private func code(_ s: Spot) -> some View {
        let lines: [AttributedString] = {
            guard let ticket = store.ticket, let root = ws.roots[ticket],
                  let text = try? String(contentsOf: root.appendingPathComponent(s.file), encoding: .utf8) else { return [] }
            return CodeRow.highlight(text, path: s.file)
        }()
        let n = Tuning.Spots.previewLines
        let focus = s.line - 1
        let from = max(0, min(focus - 4, lines.count - n))
        return VStack(alignment: .leading, spacing: 0) {
            Text(s.file).font(Skin.mono(10.5)).foregroundStyle(Skin.dim).padding(.horizontal, 10).padding(.bottom, 6)
            ForEach(from..<max(from, min(from + n, lines.count)), id: \.self) { i in
                CodeRow(number: i + 1, text: lines[i], focused: i == focus, font: Skin.codeSm)
                    .background(i == focus ? Skin.focusTint : .clear)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 520, alignment: .topLeading)
        .background(Skin.bg, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Skin.lineStrong, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

/// How the panel and the header's hover name a spot.
enum SpotName {
    /// The function around the spot, `name` in Rust and `name()` elsewhere, as the prototype writes it.
    static func function(_ s: Spot) -> String? {
        guard let f = s.function else { return nil }
        return s.file.hasSuffix(".rs") ? f : "\(f)()"
    }

    static func ago(_ d: Date) -> String {
        guard d != .distantPast else { return "" }
        let m = Int(-d.timeIntervalSinceNow / 60)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : "\(m / 60) h ago"
    }
}

/// The editor header's quiet strip: a two-letter tile per pin (the open file's lit), then a dot per recent spot.
struct SpotStrip: View {
    @Environment(SpotStore.self) private var store
    @State private var hovered: String?

    var body: some View {
        let spots = store.spots
        let current = spots.current?.file
        HStack(spacing: 9) {
            if let h = hovered { Text(h).font(Skin.caption).foregroundStyle(Skin.dim).transition(.opacity) }
            ForEach(spots.slots.indices, id: \.self) { i in
                if let s = spots.target(slot: i) {
                    let on = s.file == current
                    // A two-letter tile, like an element in the periodic table: the icon alone cannot tell two Rust files apart.
                    Text(Spots.monogram(s.file)).font(Skin.mono(10, on ? .semibold : .regular)).foregroundStyle(on ? Skin.fileIcon(s.file).tint : Skin.dim)
                        .frame(width: 20, height: 18)
                        .background(on ? Skin.cardSelected : Skin.card, in: RoundedRectangle(cornerRadius: Skin.radiusXs))
                        .overlay(RoundedRectangle(cornerRadius: Skin.radiusXs).stroke(on ? Skin.blue : Skin.line, lineWidth: 1))
                        .contentShape(Rectangle())
                        .onHover { hovered = $0 ? name(s, key: "⌃\(i + 1)") : nil }
                        .onTapGesture { store.jump(slot: i) }
                }
            }
            if !spots.pinned.isEmpty, !spots.dots.isEmpty { Rectangle().fill(Skin.line).frame(width: 1, height: 12) }
            ForEach(Array(spots.dots.enumerated()), id: \.offset) { i, s in
                Circle().fill(i == 0 ? Skin.soft : Skin.faint).frame(width: 5, height: 5)
                    .frame(width: 9, height: 14).contentShape(Rectangle())
                    .onHover { hovered = $0 ? name(s, key: i == 0 ? "⌃Tab" : nil) : nil }
                    .onTapGesture { store.open(s) }
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    private func name(_ s: Spot, key: String?) -> String {
        let n = (s.file as NSString).lastPathComponent + (SpotName.function(s).map { " › \($0)" } ?? "")
        return key.map { "\($0)  \(n)" } ?? n
    }
}
