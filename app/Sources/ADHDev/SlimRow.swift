import ADHDevCore
import SwiftUI

typealias Options = [(value: String, label: String)]

/// The choices of the settings that have a fixed set of values.
enum SettingOptions {
    static let kinds: Options = [("employer", "Employer"), ("client", "Client"), ("personal", "Personal")]
    static let statuses: Options = [("active", "Active"), ("paused", "Paused"), ("closed", "Closed")]
    static let jira: Options = [("ingest", "Ingest"), ("daemon", "Daemon"), ("off", "Off")]
    static let dueModes: Options = [("write_back", "Write back to Notion"), ("override", "Local override"), ("local_only", "Local tasks only")]
    static let archive: Options = [("1", "1 day"), ("7", "7 days"), ("30", "30 days")]

    static func label(_ value: String, in o: Options) -> String { o.first { $0.value == value }?.label ?? value }
}

/// A labelled field of the slim options row.
private struct SlimField<C: View>: View {
    @Environment(\.skin) private var skin
    let label: String
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(skin.font(.label, 10, .heavy)).textCase(skin.caps).opacity(skin.dim(0.55))
            content
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: skin.r(8)).fill(skin.ink.ink.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: skin.r(8)).stroke(skin.ink.ink.opacity(0.1))))
        }
    }
}

/// A text setting that saves on ⏎.
struct SlimText: View {
    @Environment(\.skin) private var skin
    let label: String
    let value: String
    var placeholder = ""
    let onCommit: (String) -> Void
    @State private var text = ""

    var body: some View {
        SlimField(label: label) {
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(skin.font(.body, 12)).onSubmit { onCommit(text) }
        }
        .onAppear { text = value }
        .onChange(of: value) { _, v in text = v }
    }
}

/// A choice setting that saves when picked. `blank` names the unset state.
struct SlimMenu: View {
    @Environment(\.skin) private var skin
    let label: String
    let options: Options
    var blank: String?
    let value: String
    let onPick: (String) -> Void

    var body: some View {
        SlimField(label: label) {
            Menu {
                if let blank { Button(blank) { onPick("") } }
                ForEach(options, id: \.value) { o in Button(o.label) { onPick(o.value) } }
            } label: {
                HStack(spacing: 6) {
                    Text(value.isEmpty ? blank ?? "none" : SettingOptions.label(value, in: options)).font(skin.font(.body, 12)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).opacity(skin.dim(0.5))
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }
    }
}

/// The Palaver project of an account or project. Always offers "none", also when Palaver returns nothing or fails.
struct PalaverMenu: View {
    @Environment(BoardStore.self) private var store
    let value: String
    let onPick: (String) -> Void
    @State private var names: [String] = []
    private struct Named: Decodable, Sendable { let name: String }

    var body: some View {
        let all = names + (value.isEmpty || names.contains(value) ? [] : [value])
        SlimMenu(label: "Palaver", options: all.map { ($0, $0) }, blank: "None", value: value, onPick: onPick)
            .task { names = (await store.call("palaver.projects", as: [Named].self) ?? []).map(\.name) }
    }
}
