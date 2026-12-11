import ADHDevCore
import SwiftUI

/// Every user setting, one panel per area, each with a RESET. Values live in `UserDefaults` under `Prefs` keys, so
/// the rest of the app reads them without going through this screen.
struct SettingsScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings").font(Skin.mono(26, .black)).textCase(.uppercase)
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
    let title: String
    let section: Prefs.Section
    @ViewBuilder let content: C

    var body: some View {
        Panel(title) { content }
            .overlay(alignment: .topTrailing) {
                Chip(label: "Reset", on: false, color: Skin.dim) { Prefs.reset(section) }.padding(10)
            }
    }
}

private struct SoundPanel: View {
    var body: some View {
        SettingsPanel(title: "Sound", section: .sound) {
            LevelRow(base: Prefs.masterKey, label: ("Master").uppercased(), color: Skin.ink, big: true) { Sound.click() }
            ForEach(SoundGroup.allCases, id: \.self) { GroupSection(group: $0) }
        }
    }
}

/// A group row that expands into its sounds. Dims them while the group or the master is off.
private struct GroupSection: View {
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
            Divider().overlay(Skin.ink.opacity(0.08))
            LevelRow(base: group.key, label: (Skin.wording.soundGroup(group)).uppercased(), color: group.color, open: $open) { sounds.first.map(Sound.preview) }
            if open {
                ForEach(sounds, id: \.self) { s in
                    LevelRow(base: s.key, label: Skin.wording.sound(s), color: group.color, max: 1.5) { Sound.preview(s) }
                        .padding(.leading, 28)
                        .opacity(groupOn && master ? 1 : 0.4)
                }
            }
        }
        .opacity(master ? 1 : 0.4)
    }
}

private struct MotionPanel: View {
    var body: some View {
        SettingsPanel(title: "Haptics & motion", section: .motion) {
            ToggleRow(label: "Trackpad haptics", key: Prefs.Key.haptics, color: Skin.purple)
            ToggleRow(label: "Sparks & shockwaves", key: Prefs.Key.sparks, color: Skin.purple)
            ToggleRow(label: "Hover lift", key: Prefs.Key.hoverLift, color: Skin.purple)
            SliderRow(label: Skin.wording.shakeSetting, key: Prefs.Key.shake, range: 0...1.5, step: 0.1, color: Skin.purple) { "\(Int(($0 * 100).rounded()))%" }
            ToggleRow(label: Skin.wording.crabsSetting, key: Prefs.Key.crabs, color: Skin.purple)
            ToggleRow(label: "Animated starfield", key: Prefs.Key.starfield, color: Skin.purple)
        }
    }
}

private struct FocusPanel: View {
    @Environment(BoardStore.self) private var store
    @AppStorage(Prefs.Key.focusLength) private var length = Tuning.Focus.initial
    @AppStorage(Prefs.Key.presets) private var presets = Prefs.defaultPresets

    var body: some View {
        SettingsPanel(title: "Focus timer", section: .focus) {
            row("Default length") {
                Chip(label: "−5", on: false, color: Skin.green) { set(length - Tuning.Focus.step) }
                Text("\(length) min").font(Skin.sans(11, .heavy)).frame(width: 64)
                Chip(label: "+5", on: false, color: Skin.green) { set(length + Tuning.Focus.step) }
            }
            row("Presets") {
                ForEach(Array(Prefs.presets(presets).enumerated()), id: \.offset) { i, m in
                    Chip(label: "−", on: false, color: Skin.green) { setPreset(i, m - Tuning.Focus.step) }
                    Text("\(m)").font(Skin.sans(11, .heavy)).frame(width: 30)
                    Chip(label: "+", on: false, color: Skin.green) { setPreset(i, m + Tuning.Focus.step) }
                }
            }
            ToggleRow(label: "Countdown ticks (last \(Tuning.Feedback.tickLastSeconds) s)", key: Prefs.Key.countdown, color: Skin.green)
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
            Text(label).font(Skin.sans(12))
            Spacer()
            controls()
        }
    }
}

private struct BattlePanel: View {
    var body: some View {
        SettingsPanel(title: Skin.wording.battleSection, section: .battle) {
            SliderRow(label: "Typewriter speed", key: Prefs.Key.typeRate, range: 20...150, step: 5, color: Skin.red) { "\(Int($0)) c/s" }
            SliderRow(label: Skin.wording.logSizeSetting, key: Prefs.Key.logSize, range: Tuning.Battle.logSizeMin...Tuning.Battle.logSizeMax, step: 1, color: Skin.red) { "\(Int($0))" }
            ToggleRow(label: Skin.wording.logTargetSetting, key: Prefs.Key.logTargetOnly, color: Skin.red)
        }
    }
}

private struct NavigationPanel: View {
    var body: some View {
        SettingsPanel(title: "Navigation & toasts", section: .navigation) {
            ToggleRow(label: "Trackpad swipe back / forward", key: Prefs.Key.swipe, color: Skin.blue)
            SliderRow(label: "Undo toast duration", key: Prefs.Key.undoSeconds, range: 4...20, step: 1, color: Skin.blue) { "\(Int($0)) s" }
            ToggleRow(label: Skin.wording.levelBanner, key: Prefs.Key.levelBanner, color: Skin.blue)
        }
    }
}

// MARK: - Rows

private extension SoundGroup {
    var color: Color {
        switch self {
        case .interface: Skin.blue
        case .slider: Skin.amber
        case .rewards: Skin.green
        case .battle: Skin.red
        case .focus: Skin.purple
        }
    }
}

private struct RowLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Skin.sans(12)) }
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
            Text(format(value)).font(Skin.sans(11)).frame(width: 56, alignment: .trailing).opacity(0.7)
        }
    }
}

/// On/off, volume and ▶ preview of one sound level (`<base>.on` / `<base>.vol`); releasing the slider previews it.
/// With `open` it also shows the expand chevron of a group.
private struct LevelRow: View {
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
            Text(label).font(Skin.sans(big ? 14 : 12, big ? .black : open != nil ? .heavy : .regular))
                .foregroundColor(on ? Skin.ink : Skin.ink.opacity(0.35))
            Spacer()
            Chip(label: on ? "On" : "Off", on: on, color: color) { on.toggle() }
            Slider(value: $vol, in: 0...max) { editing in if !editing { preview() } }
                .tint(color).frame(width: big ? 240 : 180).disabled(!on).opacity(on ? 1 : 0.35)
            Text("\(Int((vol * 100).rounded()))%").font(Skin.sans(11)).frame(width: 42, alignment: .trailing).opacity(0.7)
            Button(action: preview) { Image(systemName: "play.fill").foregroundColor(color) }.buttonStyle(.plain)
        }
    }
}
