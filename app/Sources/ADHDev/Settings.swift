import ADHDevCore
import SwiftUI

/// Every user setting, one panel per area, each with a RESET. Values live in `UserDefaults` under `Prefs` keys, so
/// the rest of the app reads them without going through this screen.
struct SettingsScreen: View {
    @Environment(\.skin) private var skin
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings").font(skin.font(.numeral, 26, .black)).textCase(skin.caps)
                LookPanel()
                SoundPanel()
                MotionPanel()
                FocusPanel()
                BattlePanel()
                NavigationPanel()
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Panels

/// A `Panel` with a RESET chip for `section`.
private struct SettingsPanel<C: View>: View {
    @Environment(\.skin) private var skin
    let title: String
    let section: Prefs.Section
    @ViewBuilder let content: C

    var body: some View {
        Panel(title) { content }
            .overlay(alignment: .topTrailing) {
                Chip(label: "Reset", on: false, color: skin.ink.muted) { Prefs.reset(section) }.padding(10)
            }
    }
}

/// The skin picker; the top bar's ☾ / ☕ writes the same preference.
private struct LookPanel: View {
    @Environment(\.skin) private var skin
    @AppStorage(Prefs.Key.skin) private var skinID = SkinID.neon.rawValue

    var body: some View {
        Panel("Look") {
            HStack(spacing: 8) {
                RowLabel("Skin")
                Spacer()
                Chip(label: "☾ Neon", on: skin.id == .neon, color: skin.ink.primary) { skinID = SkinID.neon.rawValue }
                Chip(label: "☕ Cozy", on: skin.id == .cozy, color: skin.ink.primary) { skinID = SkinID.cozy.rawValue }
            }
        }
    }
}

private struct SoundPanel: View {
    @Environment(\.skin) private var skin
    var body: some View {
        SettingsPanel(title: "Sound", section: .sound) {
            LevelRow(base: Prefs.masterKey, label: skin.cased("Master"), color: skin.ink.ink, big: true) { Sound.click() }
            ForEach(SoundGroup.allCases, id: \.self) { GroupSection(group: $0) }
        }
    }
}

/// A group row that expands into its sounds. Dims them while the group or the master is off.
private struct GroupSection: View {
    @Environment(\.skin) private var skin
    let group: SoundGroup
    @AppStorage(Prefs.onKey(Prefs.masterKey)) private var master = true
    @State private var open = false
    @AppStorage private var groupOn: Bool

    init(group: SoundGroup) {
        self.group = group
        _groupOn = AppStorage(wrappedValue: true, Prefs.onKey(group.key))
    }

    var body: some View {
        let sounds = SoundID.allCases.filter { $0.group == group }
        VStack(spacing: 10) {
            Divider().overlay(skin.ink.ink.opacity(0.08))
            LevelRow(base: group.key, label: skin.cased(skin.wording.soundGroup(group)), color: group.color(skin), open: $open) { sounds.first.map(Sound.preview) }
            if open {
                ForEach(sounds, id: \.self) { s in
                    LevelRow(base: s.key, label: skin.wording.sound(s), color: group.color(skin), max: 1.5) { Sound.preview(s) }
                        .padding(.leading, 28)
                        .opacity(groupOn && master ? 1 : 0.4)
                }
            }
        }
        .opacity(master ? 1 : 0.4)
    }
}

private struct MotionPanel: View {
    @Environment(\.skin) private var skin
    var body: some View {
        SettingsPanel(title: "Haptics & motion", section: .motion) {
            ToggleRow(label: "Trackpad haptics", key: Prefs.Key.haptics, color: skin.ink.xp)
            ToggleRow(label: "Sparks & shockwaves", key: Prefs.Key.sparks, color: skin.ink.xp)
            ToggleRow(label: "Hover lift", key: Prefs.Key.hoverLift, color: skin.ink.xp)
            SliderRow(label: skin.wording.shakeSetting, key: Prefs.Key.shake, range: 0...1.5, step: 0.1, color: skin.ink.xp) { "\(Int(($0 * 100).rounded()))%" }
            ToggleRow(label: skin.wording.crabsSetting, key: Prefs.Key.crabs, color: skin.ink.xp)
            ToggleRow(label: skin.id == .cozy ? "Animated rain" : "Animated starfield", key: Prefs.Key.starfield, color: skin.ink.xp)
        }
    }
}

private struct FocusPanel: View {
    @Environment(\.skin) private var skin
    @Environment(BoardStore.self) private var store
    @AppStorage(Prefs.Key.focusLength) private var length = Tuning.Focus.initial
    @AppStorage(Prefs.Key.presets) private var presets = Prefs.defaultPresets

    var body: some View {
        SettingsPanel(title: "Focus timer", section: .focus) {
            row("Default length") {
                Chip(label: "−5", on: false, color: skin.ink.good) { set(length - Tuning.Focus.step) }
                Text("\(length) min").font(skin.font(.label, 11, .heavy)).frame(width: 64)
                Chip(label: "+5", on: false, color: skin.ink.good) { set(length + Tuning.Focus.step) }
            }
            row("Presets") {
                ForEach(Array(Prefs.presets(presets).enumerated()), id: \.offset) { i, m in
                    Chip(label: "−", on: false, color: skin.ink.good) { setPreset(i, m - Tuning.Focus.step) }
                    Text("\(m)").font(skin.font(.label, 11, .heavy)).frame(width: 30)
                    Chip(label: "+", on: false, color: skin.ink.good) { setPreset(i, m + Tuning.Focus.step) }
                }
            }
            ToggleRow(label: "Countdown ticks (last \(Tuning.Feedback.tickLastSeconds) s)", key: Prefs.Key.countdown, color: skin.ink.good)
        }
        // RESET removes the stored value; the idle ring and the START button follow the length.
        .onChange(of: length) { _, v in store.focusLength = FocusTimer.clamp(v) }
    }

    private func set(_ minutes: Int) { length = FocusTimer.clamp(minutes) }

    private func setPreset(_ i: Int, _ minutes: Int) {
        var p = Prefs.presets(presets)
        p[i] = FocusTimer.clamp(minutes)
        presets = p.map(String.init).joined(separator: ",")
    }

    private func row(_ label: String, @ViewBuilder _ controls: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(label).font(skin.font(.label, 12))
            Spacer()
            controls()
        }
    }
}

private struct BattlePanel: View {
    @Environment(\.skin) private var skin
    var body: some View {
        SettingsPanel(title: skin.wording.battleSection, section: .battle) {
            SliderRow(label: "Typewriter speed", key: Prefs.Key.typeRate, range: 20...150, step: 5, color: skin.ink.hp) { "\(Int($0)) c/s" }
            SliderRow(label: skin.wording.logSizeSetting, key: Prefs.Key.logSize, range: Tuning.Battle.logSizeMin...Tuning.Battle.logSizeMax, step: 1, color: skin.ink.hp) { "\(Int($0))" }
            ToggleRow(label: skin.wording.logTargetSetting, key: Prefs.Key.logTargetOnly, color: skin.ink.hp)
        }
    }
}

private struct NavigationPanel: View {
    @Environment(\.skin) private var skin
    var body: some View {
        SettingsPanel(title: "Navigation & toasts", section: .navigation) {
            ToggleRow(label: "Trackpad swipe back / forward", key: Prefs.Key.swipe, color: skin.ink.primary)
            SliderRow(label: "Undo toast duration", key: Prefs.Key.undoSeconds, range: 4...20, step: 1, color: skin.ink.primary) { "\(Int($0)) s" }
            ToggleRow(label: skin.wording.levelBanner, key: Prefs.Key.levelBanner, color: skin.ink.primary)
        }
    }
}

// MARK: - Rows

private extension SoundGroup {
    func color(_ skin: Skin) -> Color {
        switch self {
        case .interface: skin.ink.primary
        case .slider: skin.ink.heat
        case .rewards: skin.ink.good
        case .battle: skin.ink.hp
        case .focus: skin.ink.xp
        }
    }
}

private struct RowLabel: View {
    @Environment(\.skin) private var skin
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(skin.font(.label, 12)) }
}

private struct ToggleRow: View {
    let label: String, color: Color
    @AppStorage private var on: Bool

    init(label: String, key: String, color: Color) {
        self.label = label; self.color = color
        _on = AppStorage(wrappedValue: true, key)
    }

    var body: some View {
        HStack {
            RowLabel(label)
            Spacer()
            Chip(label: on ? "On" : "Off", on: on, color: color) { on.toggle() }
        }
    }
}

private struct SliderRow: View {
    @Environment(\.skin) private var skin
    let label: String, range: ClosedRange<Double>, step: Double, color: Color, format: (Double) -> String
    @AppStorage private var value: Double

    init(label: String, key: String, range: ClosedRange<Double>, step: Double, color: Color, format: @escaping (Double) -> String) {
        self.label = label; self.range = range; self.step = step; self.color = color; self.format = format
        _value = AppStorage(wrappedValue: range.lowerBound, key)
    }

    var body: some View {
        HStack {
            RowLabel(label)
            Spacer()
            Slider(value: $value, in: range, step: step).tint(color).frame(width: 200)
            Text(format(value)).font(skin.font(.label, 11)).frame(width: 56, alignment: .trailing).opacity(skin.dim(0.7))
        }
    }
}

/// On/off, volume and ▶ preview of one sound level (`<base>.on` / `<base>.vol`); releasing the slider previews it.
/// With `open` it also shows the expand chevron of a group.
private struct LevelRow: View {
    @Environment(\.skin) private var skin
    let label: String, color: Color
    var big = false
    var max = 1.0
    var open: Binding<Bool>?
    let preview: () -> Void
    @AppStorage private var on: Bool
    @AppStorage private var vol: Double

    init(base: String, label: String, color: Color, big: Bool = false, max: Double = 1, open: Binding<Bool>? = nil, preview: @escaping () -> Void) {
        self.label = label; self.color = color; self.big = big; self.max = max; self.open = open; self.preview = preview
        _on = AppStorage(wrappedValue: true, Prefs.onKey(base))
        _vol = AppStorage(wrappedValue: 1, Prefs.volKey(base))
    }

    var body: some View {
        HStack(spacing: 12) {
            if let open {
                Button { withAnimation(.spring(response: 0.3)) { open.wrappedValue.toggle() } } label: {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").frame(width: 16)
                }
                .buttonStyle(.plain)
            }
            Text(label).font(skin.font(.label, big ? 14 : 12, big ? .black : open != nil ? .heavy : .regular))
                .foregroundColor(on ? skin.ink.ink : skin.ink.ink.opacity(0.35))
            Spacer()
            Chip(label: on ? "On" : "Off", on: on, color: color) { on.toggle() }
            Slider(value: $vol, in: 0...max) { editing in if !editing { preview() } }
                .tint(color).frame(width: big ? 240 : 180).disabled(!on).opacity(on ? 1 : 0.35)
            Text("\(Int((vol * 100).rounded()))%").font(skin.font(.label, 11)).frame(width: 42, alignment: .trailing).opacity(skin.dim(0.7))
            Button(action: preview) { Image(systemName: "play.fill").foregroundColor(color) }.buttonStyle(.plain)
        }
    }
}
