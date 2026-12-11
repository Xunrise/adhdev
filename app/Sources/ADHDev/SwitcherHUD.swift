import ADHDevCore
import SwiftUI

/// The ⌥Tab HUD: one tile per ticket, most recent first, over a dimmed window. Letting go of ⌥ switches.
struct SwitcherHUD: View {
    @Environment(\.skin) private var skin
    @Environment(WorkspaceStore.self) private var ws
    @Environment(BoardStore.self) private var store

    var body: some View {
        if let sw = ws.switcher {
            ZStack {
                skin.ink.ink.opacity(0.35).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(sw.items.enumerated()), id: \.element) { i, key in
                            tile(key, selected: i == sw.index, here: key == ws.active)
                        }
                    }
                    HStack(spacing: 18) {
                        Text("release ⌥ to switch")
                        Text("⌥Tab next · ⌥⇧Tab back")
                        Text("⌘1–3 modes inside a ticket")
                        Text("esc stay")
                    }
                    .font(skin.font(.label, 10)).opacity(skin.dim(0.6))
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: skin.r(16)).fill(skin.ink.bg).overlay(RoundedRectangle(cornerRadius: skin.r(16)).stroke(skin.ink.ink.opacity(0.15))))
                .shadow(color: skin.ink.ink.opacity(0.3), radius: 30, y: 16)
            }
            .transition(.opacity)
        }
    }

    private func tile(_ key: String, selected: Bool, here: Bool) -> some View {
        let mode = ws.workspace.mode(of: key)
        let visited = ws.workspace.visitedModes(key)
        let title = store.entries["adhd:" + key]?.item.title ?? ws.titles[key] ?? ""
        let color = WorkChrome.roleColor(mode, skin)
        return VStack(alignment: .leading, spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(height: 3)
            Text(key).font(skin.font(.label, 11, .heavy)).foregroundColor(skin.ink.primary)
            Text(title.isEmpty ? " " : title).font(skin.font(.body, 12, .bold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text(ws.workspace.lastFocus(key)).font(skin.font(.code, 10.5)).lineLimit(2).opacity(skin.dim(0.7))
            HStack(spacing: 9) {
                ForEach(WorkMode.allCases, id: \.self) { m in
                    Text("\(visited.contains(m) ? "●" : "○") \(m.label)").font(skin.font(.label, 10, m == mode ? .heavy : .regular))
                        .opacity(m == mode ? 1 : visited.contains(m) ? 0.7 : 0.35).lineLimit(1).fixedSize()
                }
                Spacer(minLength: 0)
                Text(here ? "here now" : ago(ws.workspace.lastSeen(key))).font(skin.font(.label, 10)).opacity(skin.dim(0.6)).lineLimit(1).fixedSize()
            }
        }
        .padding(10)
        .frame(width: selected ? 290 : 270, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: skin.r(12)).fill(skin.ink.primary.opacity(selected ? 0.12 : 0.03)))
        .overlay(RoundedRectangle(cornerRadius: skin.r(12)).stroke(selected ? skin.ink.primary : skin.ink.ink.opacity(0.1), lineWidth: selected ? 2 : 1))
    }

    private func ago(_ d: Date?) -> String {
        guard let d else { return "on the board" }
        let m = Int(-d.timeIntervalSinceNow / 60)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : "\(m / 60) h ago"
    }
}

/// What the shell's chrome says about a mode, drawn in skin colours.
enum WorkChrome {
    /// Planning is amber, implementing green, reviewing violet.
    static func roleColor(_ m: WorkMode, _ skin: Skin) -> Color {
        switch m {
        case .plan: skin.ink.warn
        case .code: skin.ink.good
        case .review: skin.ink.xp
        }
    }
}
