import ADHDevCore
import SwiftUI

/// The editor header's language label: the file's language and its server's state; click to choose another (also ␣t).
struct LanguageLabel: View {
    let model: WorkbenchModel

    var body: some View {
        let hub = model.hub
        let language = model.fileLanguage
        Menu {
            ForEach(Languages.all) { l in Button("\(l.name)   ␣t\(String(l.leaderKey))") { model.setLanguage(l.id) } }
            Divider()
            Button("Plain text   ␣t\(String(Languages.plainKey))") { model.setLanguage(Languages.plain) }
            Button("Detect from name   ␣t\(String(Languages.autoKey))") { model.setLanguage(nil) }
        } label: {
            HStack(spacing: 4) {
                Circle().fill(dot).frame(width: 6, height: 6)
                Text(language?.name ?? "Plain text").lineLimit(1)
                Text("▾").foregroundStyle(Skin.faint)
            }
            .font(Skin.caption)
            .foregroundStyle(hub.override(for: model.openPath) != nil ? Skin.blue : Skin.dim)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(model.languageState)
    }

    private var dot: Color {
        switch model.hub.route(for: model.openPath) {
        case .server: model.hub.ready(for: model.openPath) != nil ? Skin.green : Skin.amber
        case .missing: Skin.red
        case .none, .disabled: Skin.faint
        }
    }
}

/// One quiet line under the editor when the file's language has a server that is not installed.
struct LanguageOffer: View {
    let model: WorkbenchModel
    private let store = LanguageStore.shared

    var body: some View {
        if case .missing(let l) = model.hub.route(for: model.openPath) {
            let job = store.jobs[l.id]
            Rectangle().fill(Skin.line).frame(height: 1)
            HStack(spacing: 8) {
                if job?.running == true {
                    ProgressView().controlSize(.mini)
                    Text("Installing \(l.server.name)…").foregroundStyle(Skin.blue)
                    Text(job?.lines.last ?? "").foregroundStyle(Skin.faint).lineLimit(1)
                } else if let command = l.server.install {
                    if let job, job.failed {
                        Text("\(l.server.name) install failed · \(job.lines.last ?? "exit \(job.exit ?? -1)")").foregroundStyle(Skin.red).lineLimit(1)
                    } else {
                        Text("\(l.name) server not installed").foregroundStyle(Skin.faint)
                    }
                    Text("·").foregroundStyle(Skin.faint)
                    Button(job?.failed == true ? "Retry" : "Install") { store.install(l) }
                        .buttonStyle(.plain).foregroundStyle(Skin.blue).help(command)
                } else {
                    Text("\(l.name) server not found · \(l.server.installNote ?? "install \(l.server.name)")").foregroundStyle(Skin.faint)
                }
                Spacer()
            }
            .font(Skin.caption)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Skin.win)
        }
    }
}

/// Settings: one row per language with its server, whether it was found, an on/off switch and Install.
struct LanguagesPanel: View {
    private let store = LanguageStore.shared
    @State private var editing: String?
    @State private var path = ""

    var body: some View {
        Panel("Languages") {
            ForEach(Array(Languages.all.enumerated()), id: \.element.id) { i, l in
                if i > 0 { Divider().overlay(Skin.line) }
                row(l)
            }
        }
        .overlay(alignment: .topTrailing) {
            Chip(label: "Reset", on: false, color: Skin.dim) {
                Prefs.reset(.languages)
                store.refresh()
                NotificationCenter.default.post(name: .languagesChanged, object: nil)
            }.padding(10)
        }
        .onAppear { store.refresh() }
    }

    private func row(_ l: Language) -> some View {
        let status = store.status(l)
        let job = store.jobs[l.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.name).font(Skin.sans(12, .semibold)).foregroundStyle(status == .disabled ? Skin.faint : Skin.ink)
                    Text(l.server.name + (l.server.args.isEmpty ? "" : " " + l.server.args.joined(separator: " ")))
                        .font(Skin.mono(10.5)).foregroundStyle(Skin.dim)
                }
                Spacer()
                statusLabel(status)
                if let command = l.server.install {
                    Chip(label: job?.running == true ? "Installing…" : "Install", on: false, color: Skin.blue) { store.install(l) }
                        .disabled(job?.running == true).help(command)
                } else if let note = l.server.installNote {
                    Text(note).font(Skin.caption).foregroundStyle(Skin.faint)
                }
                Chip(label: status == .disabled ? "Off" : "On", on: status != .disabled, color: Skin.green) {
                    store.setEnabled(status == .disabled, l)
                }
            }
            if let job, job.running || job.failed {
                Text(job.lines.joined(separator: "\n")).font(Skin.mono(10.5)).foregroundStyle(job.failed ? Skin.red : Skin.soft)
                    .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
            }
            if editing == l.id {
                HStack {
                    TextField("/path/to/\(l.server.executable)", text: $path).textFieldStyle(.roundedBorder).font(Skin.mono(11))
                        .onSubmit { store.setCustomPath(path, l); editing = nil }
                    Chip(label: "Save", on: true, color: Skin.blue) { store.setCustomPath(path, l); editing = nil }
                }
            } else {
                Button {
                    path = store.custom[l.id] ?? ""
                    editing = l.id
                } label: {
                    Text(store.custom[l.id].map { "custom: \($0)" } ?? "Custom executable…").font(Skin.caption).foregroundStyle(Skin.faint)
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func statusLabel(_ s: LanguageStore.Status) -> some View {
        switch s {
        case .installed(let p): Text("installed").font(Skin.caption).foregroundStyle(Skin.green).help(p)
        case .notFound: Text("not found").font(Skin.caption).foregroundStyle(Skin.amber)
        case .disabled: Text("disabled").font(Skin.caption).foregroundStyle(Skin.faint)
        }
    }
}
