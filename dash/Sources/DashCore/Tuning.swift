import Foundation

/// Every tuned number of the app, pinned by `TuningTests`. Changing one is a design decision, not a refactor.
public enum Tuning {
    public enum Poll {
        public static let board: TimeInterval = 2
        public static let clock: TimeInterval = 1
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
}
