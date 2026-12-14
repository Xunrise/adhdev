import Foundation

/// Every tuned number of the app, pinned by `TuningTests`. Changing one is a design decision, not a refactor.
public enum Tuning {
    /// XP per workflow phase clear (placeholder; the daemon's `PHASE_XP`).
    public static let phaseClearXP = 60

    public enum Poll {
        public static let board: TimeInterval = 2
        public static let clock: TimeInterval = 1
        /// Fights list and the watched sessions.
        public static let fights: TimeInterval = 1
    }

    /// The one-click check that completes list rows.
    public enum Check {
        public static let size = 24.0
        /// Width the check (and a done row's undo) occupies in a row.
        public static let slot = 196.0
        public static let pop = 1.3
        public static let hoverScale = 1.08
        public static let stroke = 0.16
        public static let sparkDistance = 30.0
        public static let burst = 0.45
    }

    /// Press-hold-release for heavy completions (defeat a boss, close from the task view).
    public enum Hold {
        public static let width = 160.0
        public static let height = 34.0
        /// Seconds of holding to arm; the steps shorten from `firstStep` to `lastStep` on the way.
        public static let duration = 0.8
        public static let firstStep = 0.13
        public static let lastStep = 0.04
        /// Tremble in points at full charge, and how often it moves while armed.
        public static let tremble = 3.0
        public static let trembleInterval = 0.03
        /// The squeeze at full charge (scale 1 - squeeze), and the pop on release.
        public static let squeeze = 0.06
        public static let pop = 1.12
        public static let grindGainBase = 0.35
        public static let grindGainSlope = 0.65
        public static let grindFreqBase = 38.0
        public static let grindFreqSlope = 70.0
        /// "Nope" plays when released above this charge without arming.
        public static let nopeAbove = 0.08
        public static let drainResponse = 0.4
        public static let drainDamping = 0.7
        public static let burst = 0.55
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
        /// The charge fills to this while held; the action runs on release (or press), never after a delay.
        public static let chargeHold = 0.7
        public static let chargeHoldDuration = 0.6
        /// A chart bar's fill completes over this on release.
        public static let chargeCompletion = 0.07
        public static let burstDuration = 0.5
        /// The pop, flash and sparks that follow an action.
        public static let afterglow = 0.35
        public static let afterglowPop = 0.09
        public static let rippleDuration = 0.55
        public static let sparks = 14
        /// A drag shorter than this still counts as a click.
        public static let clickSlop = 6.0
        public static let screenResponse = 0.38
        public static let screenDamping = 0.8
        /// The sidebar's selection highlight moving to the picked entry.
        public static let selectionResponse = 0.22
        public static let selectionDamping = 0.75
        /// Bar glow-fill while the press is held, in `barFillSteps` ticks (one haptic and sound each). Steps closer
        /// than about 20 ms blur into one buzz on the trackpad.
        public static let barFill = 0.4
        public static let barFillSteps = 8
        /// A press released off its bar drains the fill over this.
        public static let barDrain = 0.15
        /// On release, navigation runs this long after the burst starts.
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
        /// Tasks the sidebar's Recent section keeps, and how many show before it scrolls.
        public static let recentLimit = 20
        public static let recentVisible = 5
        /// Opened tasks remembered between launches.
        public static let openedLimit = 50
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

    /// The workbench shell: Plan · Code · Review.
    public enum Shell {
        /// Tickets the ⌥Tab switcher offers at most.
        public static let switcherLimit = 6
        /// The HUD's tiles: width of a tile and of the selected one, the gap between, the HUD's padding and the margin kept
        /// clear on each side of the window. Wider than that and the switcher is a list.
        public static let switcherTile: Double = 290
        public static let switcherTileSelected: Double = 320
        public static let switcherGap: Double = 10
        public static let switcherPad: Double = 18
        public static let switcherMargin: Double = 24
        /// Rows the repo picker shows at once.
        public static let repoRows = 10
    }

    /// ⌃Tab, the pins and the editor header's tiles and dots.
    public enum Spots {
        public static let pins = 4
        /// Spots remembered per ticket.
        public static let recent = 12
        /// Dots shown in the editor header.
        public static let dots = 4
        /// A ⌃Tab flick jumps back without the panel; holding ⌃ past this long shows it.
        public static let hudDelay: TimeInterval = 0.18
        /// Lines of code in the panel's preview.
        public static let previewLines = 12
    }

    /// The editor's vim layer.
    public enum Vim {
        /// A leader key that is bound and also starts longer keys (␣r and ␣rn) waits this long for the next key, then runs.
        public static let leaderTimeout = 1.0
        /// Lines ⌃f and ⌃b keep from the page they leave.
        public static let pageOverlap = 2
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

    /// The Manage overlay. The spring is read through `Motion.manageResponse` and friends.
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

    /// The look's layout numbers (design-system tokens), read by `Skin`.
    public enum Look {
        public static let topbarH = 38.0
        public static let hintbarH = 28.0
        /// The role colour band under the top bar.
        public static let roleBandH = 3.0
        public static let codeLineH = 20.0
        /// Eye column (18), right-aligned line numbers (34) and their gap (14).
        public static let gutterW = 66.0
        /// The centred editor column.
        public static let editorW = 760.0
        public static let fileTreeW = 250.0
        public static let minimapW = 176.0
    }

    /// Marks in the gutter, at the caret and on the minimap.
    public enum Marks {
        /// How long the buffer rests before the daemon is asked what changed against HEAD.
        public static let linesDelay = 0.4
        /// The who-wrote-it stripe: left edge in the gutter (right of the eye column) and width; yours is this opaque, and
        /// the row Claude wrote is tinted this much.
        public static let whoX = 18.0
        public static let whoW = 2.0
        public static let youOpacity = 0.7
        public static let claudeTint = 0.07
        /// The change bar's left edge in the gutter, and its width.
        public static let changeBarX = 57.0
        public static let changeBarW = 3.0
        /// The widest the caret line's trailing text (the blame) may be.
        public static let caretTextW = 380.0
        /// SwiftUI sets 11 pt text a little looser than AppKit's `draw`, which the design was drawn with.
        public static let caretTextKern = 0.08
        /// A change tick on the minimap's right edge, and a deleted tick.
        public static let tickW = 4.0
        public static let deletedTickW = 6.0
    }

    /// Pseudocode over blurred code: the blur, and how much of the page colour backs each line of pseudocode.
    public enum Veil {
        /// Blur radius in points, and how much of the code's own ink shows through the blur.
        public static let blurRadius = 3.5
        public static let opacity = 0.42
        /// How much of the page colour backs a pseudocode line, so the blurred code does not show through its letters.
        public static let markCover = 0.55
        /// The gutter eye: its symbol size, and how much of its colour shows while the block is blurred.
        public static let eyeSize = 9.0
        public static let eyeBlurred = 0.8
        /// The "Blur as one" pill: text size, gap to the editor's right edge.
        public static let pillFontSize = 11.5
        public static let pillTrail = 16.0
    }

    /// Claude's pseudocode, asked one item (function, type) at a time.
    public enum Pseudo {
        /// Items asked at once for the open file; the daemon caps all its `claude` processes as well.
        public static let parallel = 4
        /// Items shorter than this many lines stay code: there is nothing to outline.
        public static let minLines = 3
    }

    /// The file tree over the editor's left margin, and the visit path beside its rows in Review.
    public enum Tree {
        /// The tree pinned in Review is this wide, so the tree and the path fit the margin beside the centred editor.
        public static let reviewWidth = 216.0
        public static let rowHeight = 22.0
        public static let indent = 12.0
        public static let stepWidth = 12.0
        /// A path keeps this many steps, the latest.
        public static let pathSteps = 14
        /// A filter lists at most this many files.
        public static let filterLimit = 200
    }

    /// The language server's features in the editor.
    public enum Intel {
        /// A diagnostic's caret text is cut to this many characters (the line's end has room for one line of it).
        public static let messageLimit = 120
        /// The width of the lists over the left margin.
        public static let listW = 340.0
        /// How long typing rests before a completion or signature help asked for by a trigger character goes out.
        public static let typingDelay = 0.12
        /// Rows a card at the caret shows at once, its width, and its gap to the caret's row.
        public static let popupRows = 8
        public static let popupW = 460.0
        public static let popupGap = 2.0
        /// How long the caret rests on a line before it is asked whether code actions exist there (the lightbulb).
        public static let actionsDelay = 0.5
        /// How long the symbol search's query rests before the server is asked; a quarter of the most rows it shows.
        public static let symbolDelay = 0.15
        public static let listRows = 30
        /// How long scrolling or editing rests before the visible lines' inlay hints are asked for again.
        public static let hintsDelay = 0.3
        /// Up to this many lines a file's inlay hints are fetched whole, once per text; longer ones ask per viewport.
        public static let fullHintsMaxLines = 5_000
        /// Inlay hints: text size, and the room around a label inside its chip.
        public static let hintFontSize = 11.0
        public static let hintPad = 3.0
    }

    /// The focus lanes: the callers, uses and tests round the function under the caret.
    public enum Lanes {
        /// How long the caret rests in another function before the lanes follow it.
        public static let followDelay = 0.4
        /// How many calls up the callers are followed looking for tests that reach the function.
        public static let hops = 2
        /// Callers followed per hop.
        public static let callersPerHop = 12
        /// Preview lines: a caller or reference shows its call site and this many lines either side; the others show this many from their name.
        public static let previewAround = 1
        public static let previewLines = 4
        /// A card's code that Claude reads: at most this many lines of the function, or this many either side of a reference.
        public static let contextLines = 40
        public static let contextAround = 12
        /// How far above a reference its enclosing function is looked for, and how far below a test's name its references are its own.
        public static let ownerLookback = 30
        public static let testSpan = 60
        /// The width of a lane's column, and the opacity of the lanes while the code has the keys.
        public static let columnW = 380.0
        public static let dimmed = 0.55
    }
}
