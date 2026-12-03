import Foundation

/// Every tuned number of the app, pinned by `TuningTests`. Changing one is a design decision, not a refactor.
public enum Tuning {
    public enum Poll {
        public static let board: TimeInterval = 2
        public static let clock: TimeInterval = 1
        /// Fights list and the watched sessions.
        public static let fights: TimeInterval = 1
    }

    /// The heavy slide-to-complete control.
    public enum Slider {
        public static let width = 196.0
        public static let knob = 34.0
        public static let travel = 158.0  // width - knob - 4
        /// Raw drag below this only strains the knob.
        public static let stick = 45.0
        public static let stickFriction = 0.06
        /// Resistance curve: travel * (1 - e^(-eff / (resistance * travel))).
        public static let resistance = 0.35
        public static let knobResponse = 0.42
        public static let knobDamping = 0.92
        public static let commitAt = 0.9
        public static let detents = 8
        public static let grindGainBase = 0.35
        public static let grindGainSlope = 0.65
        public static let grindFreqBase = 38.0
        public static let grindFreqSlope = 70.0
        /// "Nope" plays when released above this progress without committing.
        public static let nopeAbove = 0.08
        public static let returnResponse = 0.5
        public static let returnDamping = 0.72
        public static let lockResponse = 0.26
        public static let lockDamping = 0.5
        /// `onComplete` runs this long after the lock.
        public static let completeDelay = 0.12
    }

    public enum Juice {
        public static let hoverResponse = 0.22
        public static let hoverDamping = 0.5
        public static let hoverLift = 1.03
        public static let pressResponse = 0.16
        public static let pressDamping = 0.45
        public static let pressScale = 0.95
        public static let popResponse = 0.2
        public static let popDamping = 0.35
        public static let popExtraLift = 0.05
        /// The charge fills to this while held, then to 1 over `chargeCompletion`.
        public static let chargeHold = 0.7
        public static let chargeHoldDuration = 0.6
        public static let chargeCompletion = 0.07
        /// The action runs this long after the click.
        public static let actionDelay = 0.16
        public static let burstDuration = 0.5
        public static let rippleDuration = 0.55
        public static let sparks = 14
        /// A drag shorter than this still counts as a click.
        public static let clickSlop = 6.0
        public static let screenResponse = 0.38
        public static let screenDamping = 0.8
        /// Bar glow-fill, then navigation this much later.
        public static let barFill = 0.2
        public static let barNavigationDelay = 0.09
    }

    public enum Feedback {
        public static let undoToast: TimeInterval = 8
        public static let levelUpBanner: TimeInterval = 2.2
        public static let swipeDistance = 140.0
        /// A swipe needs |dx| > swipeDominance * |dy|.
        public static let swipeDominance = 2.0
        public static let tickLastSeconds = 10
        public static let historyLimit = 30
    }

    /// Keyboard navigation and the ⌘K picker.
    public enum Keys {
        /// Rows moved by ⌃d / ⌃u.
        public static let page = 10
        /// How long the mute toast stays.
        public static let flashSeconds: TimeInterval = 1.2
        /// Results the picker shows at most.
        public static let pickerRows = 60
    }

    /// The pomodoro widget.
    public enum Focus {
        public static let presets = [15, 25, 50]
        public static let initial = 25
        public static let step = 5
        public static let minimum = 5
        public static let maximum = 120
        /// The ring turns orange below this many seconds.
        public static let warnBelow: TimeInterval = 60
        /// A break offered after a completed block expires this long after the block ended.
        public static let breakOfferWindow: TimeInterval = 30 * 60
    }

    /// Mana bar colours: red below `red`, amber below `amber`.
    public enum Mana {
        public static let red = 0.15
        public static let amber = 0.30
    }

    /// The battle screen.
    public enum Battle {
        /// Dialogue typewriter, characters per second.
        public static let revealRate = 55.0
        /// A letter's flight, and the gap between two letters of a volley.
        public static let flight = 0.5
        public static let letterGap = 0.035
        /// Delay between an attack starting and its orb landing (shake, dialogue start).
        public static let orbFlight = 0.35
        /// The mini crabs in the top bar and the starfield redraw this often.
        public static let miniCrabFPS = 5.0
        public static let starfieldFPS = 15.0
        /// Click a boss within this distance to target it.
        public static let pickRadius = 90.0
        public static let toastSeconds = 5.0
        /// Combat log text size (A-/A+).
        public static let logSizeMin = 8.0
        public static let logSizeMax = 18.0
        public static let logSizeDefault = 10.0
        /// Longer replies skip the per-letter pop in the input.
        public static let poppingLetters = 160
        /// A code block longer than this folds behind "show N more lines".
        public static let codeFoldLines = 7
        /// A boss's HUD (bars, status line) fades in over this long while the mouse is on it.
        public static let hudFade = 0.15
    }

    /// The fight screen's columns and the Reader. Points.
    public enum Reader {
        public static let sideWidth = 260.0
        public static let width = 440.0
        /// Reading mode: the history list and the widest the article gets.
        public static let historyWidth = 250.0
        public static let articleMax = 680.0
        /// Turns per page of the thread.
        public static let pageSize = 20
        /// Lines of the teaser on the stage.
        public static let teaserLines = 3
    }

    /// The fight stage: where bosses stand and how far they sway. Points.
    public enum Stage {
        /// A stage this wide or narrower (reading mode) stacks its bosses in a strip.
        public static let stripMaxWidth = 220.0
        /// One boss at scale 1, HUD and bubble anchor included.
        public static let footprintWidth = 130.0
        public static let footprintHeight = 140.0
        /// Kept clear at the stage edges.
        public static let margin = 8.0
        /// Nominal sway before it is clamped to the room a boss has.
        public static let swayX = 18.0
        public static let swayY = 10.0
        public static let swayPeriod = 6.0
        /// The cozy window, as a fraction of the stage, its minimum size, top offset and the gap below it.
        public static let windowWidthFraction = 0.4
        public static let windowHeightFraction = 0.24
        public static let windowMinWidth = 140.0
        public static let windowMinHeight = 70.0
        public static let windowTop = 16.0
        public static let windowGap = 12.0
        /// The cozy lamp: its width and where its shade starts.
        public static let lampWidth = 36.0
        public static let lampTop = 26.0
        /// The Neon ship's strip along the bottom, kept clear of bosses in row mode.
        public static let shipReserve = 56.0
    }

    /// Rounds: the reading credit, prep activity, the combo meter and the reward preview. Scoring itself is the
    /// daemon's; the preview constants only mirror its formula to show an estimate.
    public enum Round {
        public static let wordsPerMinute = 230.0
        /// Reading counts while the last input (move, scroll, key, click) is at most this old.
        public static let readInputWindow: TimeInterval = 10
        /// Prep counts while the last input is at most this old.
        public static let prepInputWindow: TimeInterval = 20
        /// Credited reading is posted in batches of at least this many seconds.
        public static let readBatch: TimeInterval = 5
        /// The daemon counts at most this many prep minutes.
        public static let prepMinuteCap = 10
        public static let meterMax = 2.2
        public static let meterTicks = [0.5, 1.0, 1.6]
        public static let meterWidth = 120.0
        public static let xpPerMinute = 2.0
        public static let bountyClaude = 40.0
        public static let bountySolo = 25.0
        public static let objectivesBonus = 1.25
        public static let sweepPerBoss = 0.25
        /// Summary card: each line counts up over `countDuration`, starting `countStagger` after the one before.
        public static let countDuration = 0.5
        public static let countStagger = 0.3
    }

    /// The Manage overlay. The spring is skin-aware (`Motion.manageResponse` and friends): Cozy is slower and does not overshoot.
    public enum Manage {
        public static let response = 0.45
        public static let damping = 0.78
        /// The panel springs in from below at this scale, and shrinks to `closeScale` as it fades out.
        public static let openScale = 0.94
        public static let closeScale = 0.97
        public static let enterOffset = 18.0
        /// Columns rise one after another: the first after `columnDelay`, each next one `stagger` later (the extra column last).
        public static let columnDelay = 0.08
        public static let stagger = 0.06
        public static let columnRise = 14.0
        public static let backdropFade = 0.2
        /// The quick ease-in on closing; the overlay is removed once it ends.
        public static let closeDuration = 0.16
        /// Neon's border glows once as the panel lands: up over `glowRise`, back down over `glowFade`.
        public static let glowRise = 0.2
        public static let glowFade = 0.7
        public static let glowRadius = 16.0
        public static let width = 1040.0
    }

    /// The Cozy skin's juice: slower and softer than Neon, never jumpy. Pinned by `TuningTests`.
    public enum Cozy {
        /// Dialogue, characters per second.
        public static let revealRate = 40.0
        public static let flight = 1.2
        public static let letterGap = 0.06
        public static let hoverResponse = 0.4
        public static let hoverDamping = 0.9
        public static let hoverLift = 1.01
        public static let pressScale = 0.98
        public static let pressDamping = 0.85
        public static let popLift = 0.01
        public static let popDamping = 0.85
        /// A cat that wants you plays its chime again at most this often.
        public static let needsRepeat: TimeInterval = 45
        /// The ear twitch of a cat that wants you: every `twitchEvery` seconds, for `twitchLength`.
        public static let twitchEvery = 3.0
        public static let twitchLength = 0.35
        /// The ear stays turned to you this long after the last keystroke.
        public static let earTurnHold: TimeInterval = 1
        /// Hearts when a message lands.
        public static let hearts = 3
        /// The blanket slides over the cat for this long; the lamp then fades back from its glow over `lampFade`.
        public static let tuckDuration = 1.2
        public static let lampFade: TimeInterval = 8
        /// The Manage overlay: a slower spring that settles without overshoot, and a slower stagger.
        public static let manageResponse = 0.75
        public static let manageDamping = 1.0
        public static let manageStagger = 0.1
    }
}
