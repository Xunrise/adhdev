import ADHDevCore
import AppKit
import SwiftUI

/// The language server's keys. The keys of its lists and cards, while one is open, are read by `CodeIntel.key`.
@MainActor
extension EditorKeys {
    func bindIntel(_ model: WorkbenchModel) {
        let intel = model.intel
        bind("]d", "next problem", hint: .init("]d [d", "problems", order: 65)) { [weak intel] tv in intel?.jumpDiagnostic(forward: true, in: tv) }
        bind("[d", "previous problem") { [weak intel] tv in intel?.jumpDiagnostic(forward: false, in: tv) }
        bind("gr", "references", hint: .init("gr", "references", order: 95)) { [weak intel] tv in intel?.references(in: tv) }
        // ␣r alone stays Review: it runs when no n follows.
        bind("␣rn", "rename") { [weak intel] tv in intel?.rename(in: tv) }
        bind("␣.", "code actions") { [weak intel] tv in intel?.codeActions(in: tv) }
        bind("␣i", "inlay hints") { [weak intel] _ in intel?.toggleHints() }
        bind("⌘t", "symbols", hint: .init("⌘T", "symbols", order: 96)) { [weak intel] _ in intel?.symbols() }
    }
}

// MARK: At the caret

/// The cards at the caret: a list below the caret's row (above it when the view ends first), the signature above it. They
/// are laid over the text, so the editor never moves; the mouse goes through them.
@MainActor
final class IntelOverlay {
    private unowned let textView: CodeTextView
    private var card: OverlayHost<IntelCard>?
    private var signature: OverlayHost<SignatureCard>?
    private var up = false
    /// Room round a card for its shadow.
    private let margin: CGFloat = 12

    init(textView: CodeTextView) { self.textView = textView }

    func place() {
        guard let intel = textView.model?.intel, textView.model?.projection == nil, textView.caretRect() != nil else {
            card?.isHidden = true
            signature?.isHidden = true
            return
        }
        let caret = textView.caretRect()!
        let row = textView.rowRect(line: textView.caretLine)
        let visible = textView.visibleRect
        let gap = CGFloat(Tuning.Intel.popupGap)
        let x = min(max(0, caret.minX - 8 - margin), max(0, textView.bounds.width - CGFloat(Tuning.Intel.popupW) - 2 * margin))
        let showCard = intel.completion != nil || intel.list?.kind == .actions
        if showCard {
            let h = CGFloat(Tuning.Intel.popupRows) * IntelRows.rowH + 30 + 2 * margin
            let goUp = row.maxY + h - margin > visible.maxY && row.minY - h + margin >= visible.minY
            let host = card ?? {
                let h = OverlayHost(rootView: IntelCard(intel: intel, up: goUp))
                textView.addSubview(h)
                card = h
                return h
            }()
            if goUp != up { host.rootView = IntelCard(intel: intel, up: goUp) }
            up = goUp
            host.frame = NSRect(x: x, y: goUp ? row.minY - gap - h + margin : row.maxY + gap - margin, width: CGFloat(Tuning.Intel.popupW) + 2 * margin, height: h)
            host.isHidden = false
        } else {
            card?.isHidden = true
        }
        if intel.signature != nil {
            let h = 2 * IntelRows.rowH + 2 * margin
            let host = signature ?? {
                let h = OverlayHost(rootView: SignatureCard(intel: intel))
                textView.addSubview(h)
                signature = h
                return h
            }()
            // Above the row, unless the card went there.
            let above = !(showCard && up)
            host.frame = NSRect(x: x, y: above ? row.minY - gap - h + margin : row.maxY + gap - margin, width: max(0, textView.bounds.width - x), height: h)
            host.isHidden = false
        } else {
            signature?.isHidden = true
        }
    }
}

/// A flat dark card of rows, as the tree and the ⌥Tab list draw theirs: a window of `popupRows` round the selected one.
struct IntelRows: View {
    static let rowH: CGFloat = 22
    let count: Int
    let index: Int
    let row: (Int) -> CodeIntel.Row

    var body: some View {
        let n = Tuning.Intel.popupRows
        let top = min(max(0, index - n / 2), max(0, count - n))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(top..<min(count, top + n), id: \.self) { i in
                let r = row(i)
                HStack(spacing: 8) {
                    Text(r.tag).font(Skin.mono(10.5)).foregroundStyle(Skin.purple).frame(width: 34, alignment: .leading)
                    Text(r.title).font(Skin.mono(12)).foregroundStyle(r.dim ? Skin.faint : Skin.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(r.detail).font(Skin.mono(10.5)).foregroundStyle(Skin.faint).lineLimit(1).truncationMode(.middle)
                }
                .padding(.horizontal, 8)
                .frame(height: Self.rowH)
                .background(i == index ? Skin.cardSelected : .clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(i == index ? Skin.blue : .clear, lineWidth: 1))
            }
            if count > n {
                Text("\(index + 1) of \(count)").font(Skin.micro).foregroundStyle(Skin.faint).padding(.horizontal, 8).padding(.top, 3)
            }
        }
        .padding(4)
        .frame(width: CGFloat(Tuning.Intel.popupW), alignment: .leading)
        .background(Skin.win, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
        .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(Skin.hairline, lineWidth: 1))
        .shadow(color: Skin.shadow.opacity(0.5), radius: 12, y: 6)
    }
}

/// A list at the caret, under or over its row.
struct IntelCard: View {
    let intel: CodeIntel
    let up: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if up { Spacer(minLength: 0) }
            if let c = intel.completion {
                IntelRows(count: c.shown.count, index: c.index) { i in
                    let item = c.shown[i]
                    return CodeIntel.Row(id: i, tag: LSP.kindTag(item.kind), title: item.label, detail: item.detail ?? "")
                }
            } else if let l = intel.list, l.kind == .actions {
                IntelRows(count: l.rows.count, index: l.index) { l.rows[$0] }
            }
            if !up { Spacer(minLength: 0) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The call being typed: its signature with the active parameter lit, just above the caret's row.
struct SignatureCard: View {
    let intel: CodeIntel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            if let s = intel.signature {
                let ns = s.label as NSString
                let a = s.active ?? 0..<0
                let before = ns.substring(to: a.lowerBound), active = ns.substring(with: NSRange(location: a.lowerBound, length: a.count))
                let after = ns.substring(from: a.upperBound)
                (Text(before).foregroundStyle(Skin.soft) + Text(active).foregroundStyle(Skin.blue).bold() + Text(after).foregroundStyle(Skin.soft))
                    .font(Skin.mono(12)).lineLimit(2)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Skin.win, in: RoundedRectangle(cornerRadius: Skin.radiusLg))
                    .overlay(RoundedRectangle(cornerRadius: Skin.radiusLg).stroke(Skin.hairline, lineWidth: 1))
                    .shadow(color: Skin.shadow.opacity(0.5), radius: 12, y: 6)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: Over the margin

/// References and symbols, docked over the editor's left margin as the file tree is: the editor keeps its place.
struct IntelListPanel: View {
    let intel: CodeIntel

    var body: some View {
        if let l = intel.list, l.kind != .actions {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(l.title).font(Skin.mono(11.5, .semibold)).foregroundStyle(Skin.ink).lineLimit(1)
                    Spacer()
                    if l.kind == .symbols { Kbd("Tab").font(Skin.caption) }
                }
                .padding(.horizontal, 10).frame(height: 30)
                if l.kind == .symbols {
                    HStack(spacing: 0) {
                        Text("⌕ ").foregroundStyle(Skin.faint)
                        Text(l.query).foregroundStyle(Skin.ink)
                        Rectangle().fill(Skin.blue).frame(width: 7, height: 14)
                    }
                    .font(Skin.mono(12)).padding(.horizontal, 10).padding(.bottom, 6)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(l.rows) { r in
                                row(r, selected: r.id == l.index).id(r.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { intel.pick(r.id) }
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .onChange(of: l.index, initial: true) { _, i in proxy.scrollTo(i, anchor: .center) }
                }
                if let note = l.note { Text(note).font(Skin.caption).foregroundStyle(Skin.dim).padding(10) }
            }
            .padding(.horizontal, 6)
            .frame(width: CGFloat(Tuning.Intel.listW))
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Skin.win)
            .overlay(alignment: .trailing) { Rectangle().fill(Skin.line).frame(width: 1) }
        }
    }

    private func row(_ r: CodeIntel.Row, selected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(r.tag).font(Skin.mono(10.5)).foregroundStyle(Skin.purple).frame(width: 40, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.title).font(Skin.mono(11.5)).foregroundStyle(Skin.ink).lineLimit(1)
                Text(r.detail).font(Skin.micro).foregroundStyle(Skin.faint).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(selected ? Skin.cardSelected : .clear, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? Skin.blue : .clear, lineWidth: 1))
    }
}
