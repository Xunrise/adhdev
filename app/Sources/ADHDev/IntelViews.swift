import ADHDevCore
import AppKit
import SwiftUI

/// The language server's keys. The keys of its lists, while one is open, are read by `CodeIntel.key`.
@MainActor
extension EditorKeys {
    func bindIntel(_ model: WorkbenchModel) {
        let intel = model.intel
        bind("]d", "next problem", hint: .init("]d [d", "problems", order: 65)) { [weak intel] tv in intel?.jumpDiagnostic(forward: true, in: tv) }
        bind("[d", "previous problem") { [weak intel] tv in intel?.jumpDiagnostic(forward: false, in: tv) }
        bind("gr", "references", hint: .init("gr", "references", order: 95)) { [weak intel] tv in intel?.references(in: tv) }
        // ␣r alone stays Review: it runs when no n follows.
        bind("␣rn", "rename") { [weak intel] tv in intel?.rename(in: tv) }
    }
}

// MARK: Over the margin

/// References, docked over the editor's left margin as the file tree is: the editor keeps its place.
struct IntelListPanel: View {
    let intel: CodeIntel

    var body: some View {
        if let l = intel.list {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(l.title).font(Skin.mono(11.5, .semibold)).foregroundStyle(Skin.ink).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10).frame(height: 30)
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
