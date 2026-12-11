import ADHDevCore
import SwiftUI

/// ⌃Tab: the pinned slots and the recent spots, the code at the selected one on the right.
struct SpotHUD: View {
    let spots: Spots
    let selected: Int
    let ticket: String
    let root: URL?
    @Environment(\.skin) private var skin

    var body: some View {
        let list = spots.cycle
        let pick = list.indices.contains(selected) ? list[selected] : nil
        ZStack {
            skin.ink.shade.opacity(0.55)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !spots.pinned.isEmpty {
                            label("Pinned")
                            ForEach(spots.slots.indices, id: \.self) { i in
                                if let t = spots.target(slot: i) { row(t, key: "⌃\(i + 1)", on: false, here: t.file == list.first?.file) }
                            }
                            Spacer().frame(height: 6)
                        }
                        label("Recent in \(ticket)")
                        ForEach(Array(list.enumerated()), id: \.offset) { i, s in row(s, key: nil, on: i == selected, here: i == 0) }
                    }
                    .frame(width: 400, alignment: .topLeading)
                    if let pick { preview(pick) }
                }
                hints(pinned: pick.map { spots.slot(of: $0.file) != nil } ?? false)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(skin.ink.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(skin.ink.ink.opacity(0.15)))
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.5)).padding(.leading, 8).padding(.bottom, 2)
    }

    private func row(_ s: Spot, key: String?, on: Bool, here: Bool) -> some View {
        HStack(spacing: 7) {
            if let key { Text(key).font(skin.font(.code, 10.5, .bold)).foregroundColor(skin.ink.primary).frame(width: 24, alignment: .leading) }
            Text((s.file as NSString).lastPathComponent).font(skin.font(.code, 12, .semibold)).fixedSize()
            if let f = s.function { Text("› \(f)").font(skin.font(.code, 11.5)).opacity(skin.dim(0.7)).lineLimit(1) }
            if key == nil, spots.slot(of: s.file) != nil { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundColor(skin.ink.gold) }
            Spacer(minLength: 6)
            Text("L\(s.line)").font(skin.font(.code, 10.5)).opacity(skin.dim(0.5))
            Text(here ? "here" : s.at == .distantPast ? "" : Formatting.age(s.at))
                .font(skin.font(.label, 10)).foregroundColor(here ? skin.ink.primary : skin.ink.ink)
                .opacity(here ? 1 : skin.dim(0.6)).frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(on ? skin.ink.primary.opacity(0.15) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? skin.ink.primary : .clear))
    }

    private func preview(_ s: Spot) -> some View {
        let lines = SpotPreview.lines(root: root, file: s.file, around: s.line)
        return VStack(alignment: .leading, spacing: 0) {
            Text(s.file).font(skin.font(.code, 10.5)).opacity(skin.dim(0.6)).lineLimit(1).padding(.horizontal, 10).padding(.bottom, 6)
            ForEach(lines, id: \.number) { l in
                HStack(spacing: 8) {
                    Text("\(l.number)").font(skin.font(.code, 10.5)).opacity(skin.dim(0.4)).frame(width: 32, alignment: .trailing)
                    Text(l.text.isEmpty ? " " : l.text).font(skin.font(.code, 11)).lineLimit(1)
                }
                .padding(.horizontal, 6)
                .background(l.number == s.line ? skin.ink.primary.opacity(0.15) : .clear)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 520, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 9).fill(skin.ink.shade.opacity(0.4)))
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private func hints(pinned: Bool) -> some View {
        HStack(spacing: 18) {
            hint("⌃", "release to jump")
            hint("⌃Tab", "next")
            hint("p", pinned ? "unpin" : "pin")
            hint("⌃1–4", "pinned")
            hint("esc", "stay")
        }
        .font(skin.font(.label, 11)).opacity(skin.dim(0.6))
    }

    private func hint(_ key: String, _ what: String) -> some View {
        HStack(spacing: 6) { Text(key).font(skin.font(.code, 10.5, .bold)); Text(what) }
    }
}

/// The few lines of code around a spot, read from disk.
enum SpotPreview {
    struct Line { let number: Int; let text: String }

    static func lines(root: URL?, file: String, around line: Int) -> [Line] {
        guard let root, let text = try? String(contentsOf: root.appendingPathComponent(file), encoding: .utf8) else { return [] }
        let all = text.components(separatedBy: "\n")
        let n = Tuning.Spots.previewLines
        let from = max(0, min(line - 1 - n / 3, all.count - n))
        return (from..<min(from + n, all.count)).map { Line(number: $0 + 1, text: all[$0]) }
    }
}

/// The editor header's quiet strip: a two-letter tile per pin (the open one lit), a dot per recent spot, nothing else.
struct SpotStrip: View {
    let spots: Spots
    let jump: (Int) -> Void
    let open: (Spot) -> Void
    let pin: () -> Void
    @Environment(\.skin) private var skin
    @State private var hovered: String?

    var body: some View {
        let here = spots.current?.file
        HStack(spacing: 8) {
            if let h = hovered { Text(h).font(skin.font(.label, 10)).opacity(skin.dim(0.6)).lineLimit(1) }
            ForEach(spots.slots.indices, id: \.self) { i in
                if let t = spots.target(slot: i) { tile(t, slot: i, on: t.file == here) }
            }
            if !spots.pinned.isEmpty, !spots.dots.isEmpty { Rectangle().fill(skin.ink.ink.opacity(0.15)).frame(width: 1, height: 12) }
            ForEach(Array(spots.dots.enumerated()), id: \.offset) { i, s in dot(s, first: i == 0) }
            if let here, spots.slot(of: here) == nil, spots.slots.contains(nil) { pinButton }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    private func tile(_ s: Spot, slot: Int, on: Bool) -> some View {
        Text(Spots.monogram(s.file)).font(skin.font(.code, 10, on ? .bold : .regular))
            .foregroundColor(on ? skin.ink.primary : skin.ink.ink).opacity(on ? 1 : skin.dim(0.6))
            .frame(width: 20, height: 18)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? skin.ink.primary.opacity(0.15) : skin.ink.shade.opacity(0.3)))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? skin.ink.primary : skin.ink.ink.opacity(0.15)))
            .contentShape(Rectangle())
            .onHover { hovered = $0 ? name(s, key: "⌃\(slot + 1)") : nil }
            .onTapGesture { jump(slot) }
    }

    private func dot(_ s: Spot, first: Bool) -> some View {
        Circle().fill(skin.ink.ink).opacity(skin.dim(first ? 0.55 : 0.3)).frame(width: 5, height: 5)
            .frame(width: 9, height: 14).contentShape(Rectangle())
            .onHover { hovered = $0 ? name(s, key: first ? "⌃Tab" : nil) : nil }
            .onTapGesture { open(s) }
    }

    private var pinButton: some View {
        Image(systemName: "pin").font(.system(size: 9)).opacity(skin.dim(0.4)).frame(width: 14, height: 14).contentShape(Rectangle())
            .onHover { hovered = $0 ? "Pin this file" : nil }
            .onTapGesture(perform: pin)
    }

    private func name(_ s: Spot, key: String?) -> String {
        let n = (s.file as NSString).lastPathComponent + (s.function.map { " › \($0)" } ?? "")
        return key.map { "\($0)  \(n)" } ?? n
    }
}
