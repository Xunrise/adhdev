import Foundation

/// The five families the settings screen groups sounds into.
public enum SoundGroup: String, CaseIterable, Sendable {
    case interface, slider, rewards, battle, focus

    public var label: String {
        switch self {
        case .interface: "Interface"
        case .slider: "Hold to complete"
        case .rewards: "Tasks & rewards"
        case .battle: "Battle"
        case .focus: "Focus & rounds"
        }
    }

    /// Base of this group's `.on` / `.vol` keys.
    public var key: String { "sound.group.\(rawValue)" }
}

/// Every named sound of the app, each with its own on/off and volume.
public enum SoundID: String, CaseIterable, Sendable {
    case hover, press, click, relief, nope, scrub
    case grab, grind, detent, breakaway, slam
    case done, undo, start, levelUp
    case type, backspace, volley, attack, blips, victory
    case countdown, focusDone, roundTick

    public var group: SoundGroup {
        switch self {
        case .hover, .press, .click, .relief, .nope, .scrub: .interface
        case .grab, .grind, .detent, .breakaway, .slam: .slider
        case .done, .undo, .start, .levelUp: .rewards
        case .type, .backspace, .volley, .attack, .blips, .victory: .battle
        case .countdown, .focusDone, .roundTick: .focus
        }
    }

    public var label: String {
        switch self {
        case .hover: "Hover tick"
        case .press: "Press thunk"
        case .click: "Click chime"
        case .relief: "Release burst"
        case .nope: "Back / nope"
        case .scrub: "Chart scrub"
        case .grab: "Grab"
        case .grind: "Grind"
        case .detent: "Detent tick"
        case .breakaway: "Breakaway"
        case .slam: "Slam"
        case .done: "Task done"
        case .undo: "Undo"
        case .start: "Start"
        case .levelUp: "Level up"
        case .type: "Typing"
        case .backspace: "Backspace"
        case .volley: "Letter volley"
        case .attack: "Boss attack"
        case .blips: "Dialogue blips"
        case .victory: "Victory"
        case .countdown: "Countdown tick"
        case .focusDone: "Focus block done"
        case .roundTick: "Round summary tick"
        }
    }

    /// Base of this sound's `.on` / `.vol` keys.
    public var key: String { "sound.\(rawValue)" }
}

/// User settings, stored in `UserDefaults` under flat keys so views (`@AppStorage`) and plain code read the same
/// values. Defaults equal the app's tuned behaviour (`Tuning`), so nothing changes until a setting is touched;
/// `register()` installs them at launch.
public enum Prefs {
    public enum Key {
        public static let haptics = "haptics.on"
        public static let sparks = "motion.sparks"
        public static let hoverLift = "motion.hoverLift"
        /// Battle shake strength, 0...1.5.
        public static let shake = "motion.shake"
        public static let crabs = "motion.crabs"
        public static let starfield = "motion.starfield"
        public static let focusLength = "focus.length"
        /// Three comma-separated minutes, see `presets(_:)`.
        public static let presets = "focus.presets"
        public static let countdown = "focus.countdown"
        /// Dialogue typewriter, characters per second.
        public static let typeRate = "battle.typeRate"
        public static let logSize = "combatLogSize"
        public static let logTargetOnly = "combatLogTargetOnly"
        /// The Reader's chat shows the clean thread (true) or everything (false).
        public static let readerClean = "reader.clean"
        public static let swipe = "nav.swipe"
        public static let undoSeconds = "nav.undoSeconds"
        public static let levelBanner = "nav.levelBanner"
        /// Board ref -> when it was last opened (seconds since 1970), for the sidebar's Recent section.
        public static let opened = "nav.opened"
        /// A `SkinID` raw value.
        public static let skin = "skin"
    }

    public static let defaultPresets = Tuning.Focus.presets.map(String.init).joined(separator: ",")

    public static let masterKey = "sound.master"
    public static func onKey(_ base: String) -> String { base + ".on" }
    public static func volKey(_ base: String) -> String { base + ".vol" }

    /// The settings screen's panels, each resettable on its own.
    public enum Section: CaseIterable, Sendable {
        case sound, motion, focus, battle, navigation, appearance

        /// Every key of the section with its default.
        public var defaults: [(String, Any)] {
            switch self {
            case .sound:
                ([Prefs.masterKey] + SoundGroup.allCases.map(\.key) + SoundID.allCases.map(\.key))
                    .flatMap { [(Prefs.onKey($0), true), (Prefs.volKey($0), 1.0)] as [(String, Any)] }
            case .motion:
                [(Key.haptics, true), (Key.sparks, true), (Key.hoverLift, true), (Key.shake, 1.0), (Key.crabs, true), (Key.starfield, true)]
            case .focus:
                [(Key.focusLength, Tuning.Focus.initial), (Key.presets, defaultPresets), (Key.countdown, true)]
            case .battle:
                [(Key.typeRate, Tuning.Battle.revealRate), (Key.logSize, Tuning.Battle.logSizeDefault), (Key.logTargetOnly, false), (Key.readerClean, true)]
            case .navigation:
                [(Key.swipe, true), (Key.undoSeconds, Tuning.Feedback.undoToast), (Key.levelBanner, true)]
            case .appearance:
                [(Key.skin, SkinID.neon.rawValue)]
            }
        }
    }

    /// All keys; the table behind `defaults`, so a duplicate key is visible to tests.
    public static var keys: [String] { Section.allCases.flatMap(\.defaults).map(\.0) }

    public static var defaults: [String: Any] {
        Dictionary(uniqueKeysWithValues: Section.allCases.flatMap(\.defaults))
    }

    /// One-shot copy of the old `io.cockpit.dash` domain into `d`; keys already set in `d` win.
    public static func migrate(from old: [String: Any]?, into d: UserDefaults) {
        for (k, v) in old ?? [:] where d.object(forKey: k) == nil { d.set(v, forKey: k) }
    }

    public static func register(in d: UserDefaults = .standard) { d.register(defaults: defaults) }

    /// Back to the defaults for one panel.
    public static func reset(_ section: Section, in d: UserDefaults = .standard) {
        section.defaults.forEach { d.removeObject(forKey: $0.0) }
    }

    // MARK: reading (after `register`)

    public static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    public static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }
    public static func int(_ key: String) -> Int { UserDefaults.standard.integer(forKey: key) }

    /// The chosen skin; Neon when nothing valid is stored.
    public static func skin(in d: UserDefaults = .standard) -> SkinID {
        d.string(forKey: Key.skin).flatMap(SkinID.init(rawValue:)) ?? .neon
    }

    // MARK: sound gain

    public struct Level: Equatable, Sendable {
        public var on: Bool, vol: Double
        public init(on: Bool = true, vol: Double = 1) { (self.on, self.vol) = (on, vol) }
    }

    /// Master x group x sound volume; 0 as soon as one of them is off.
    public static func gain(master: Level, group: Level, sound: Level) -> Double {
        [master, group, sound].allSatisfy(\.on) ? master.vol * group.vol * sound.vol : 0
    }

    public static func level(_ base: String, in d: UserDefaults = .standard) -> Level {
        Level(on: d.object(forKey: onKey(base)) as? Bool ?? true, vol: d.object(forKey: volKey(base)) as? Double ?? 1)
    }

    public static func gain(_ id: SoundID, in d: UserDefaults = .standard) -> Double {
        gain(master: level(masterKey, in: d), group: level(id.group.key, in: d), sound: level(id.key, in: d))
    }

    // MARK: focus presets

    /// The three preset lengths of a `Key.presets` value; the tuned ones when it does not hold exactly three numbers.
    public static func presets(_ raw: String) -> [Int] {
        let m = raw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return m.count == 3 ? m.map(FocusTimer.clamp) : Tuning.Focus.presets
    }
}
