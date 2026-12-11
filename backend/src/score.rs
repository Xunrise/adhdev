//! Pure scoring rules: no IO and no clock. Every tuned number is a named constant.
use chrono::{Days, NaiveDate};
use std::collections::{BTreeMap, BTreeSet};

/// XP for finishing an item (a ticket or an external commitment).
pub const ITEM_XP: i64 = 10;
/// Extra XP for closing a quick task: a ticket worked with Claude outside any round. Kept below a round's bounty.
pub const QUICK_XP: i64 = 15;
/// XP for clearing a workflow phase (a forward move on a ticket, once per phase). Placeholder, to be tuned.
pub const PHASE_XP: i64 = 60;
/// XP for a flat focus block (blocks fought as rounds are scored by the round instead).
pub const FOCUS_BLOCK_XP: i64 = 25;

/// Level n starts at 50·n·(n−1) XP and takes 100·n XP to finish: returns (level, XP into it, XP it needs).
pub fn level(xp: i64) -> (i64, i64, i64) {
    let xp = xp.max(0);
    let mut n = 1;
    while 50 * (n + 1) * n <= xp {
        n += 1;
    }
    (n, xp - 50 * n * (n - 1), 100 * n)
}

/// Consecutive active days ending today. Today not being active yet does not break a streak from yesterday.
pub fn streak(days: &BTreeSet<NaiveDate>, today: NaiveDate) -> i64 {
    let mut day = if days.contains(&today) { today } else { today - Days::new(1) };
    let mut n = 0;
    while days.contains(&day) {
        n += 1;
        day = day - Days::new(1);
    }
    n
}

/// The longest run of consecutive active days ever.
pub fn best_streak(days: &BTreeSet<NaiveDate>) -> i64 {
    let (mut best, mut run, mut prev) = (0, 0, None::<NaiveDate>);
    for &d in days {
        run = if prev.is_some_and(|p| p + Days::new(1) == d) { run + 1 } else { 1 };
        best = best.max(run);
        prev = Some(d);
    }
    best
}

// ---- combo meter -------------------------------------------------------------------------------------------

pub const METER_MAX: f64 = 2.2;
pub const METER_START: f64 = 0.3;
pub const METER_HALF_LIFE_S: f64 = 180.0;
/// Meter values at which the tier steps up, and the multiplier of each tier (one more than bounds).
pub const TIER_BOUNDS: [f64; 3] = [0.5, 1.0, 1.6];
pub const TIER_MULTS: [f64; 4] = [1.0, 1.5, 2.0, 3.0];
/// Unblocking a boss that waits on you: gain · e^(−wait/decay).
pub const UNBLOCK_GAIN: f64 = 0.35;
pub const UNBLOCK_DECAY_S: f64 = 90.0;
pub const STEER_LAZY: f64 = 0.03;
pub const STEER_CAP: f64 = 0.25;
pub const STEER_PER_ROOT_WORD: f64 = 0.04;
pub const LAZY_WORDS: [&str; 9] = ["ok", "okay", "yes", "continue", "go", "go on", "do it", "y", "k"];
pub const ANSWER_GAIN: f64 = 0.03;
pub const JUGGLE_GAIN: f64 = 0.08;
pub const READ_GAIN_PER_S: f64 = 0.004;
pub const TOOL_GAIN: f64 = 0.01;
pub const DEFEAT_GAIN: f64 = 0.3;
/// Meter gain of a phase clear. Placeholder, to be tuned.
pub const CLEAR_GAIN: f64 = 0.15;
/// A boss that has waited on you longer than this drains the meter, per boss and second.
pub const NEGLECT_AFTER_S: i64 = 120;
pub const NEGLECT_PER_S: f64 = 0.002;

/// Signal kinds and what they need: `wait`/`unwait` (boss starts or stops waiting on the user), `prompt` (boss, value =
/// the text sent), `answer` (a permission request answered), `juggle` (a prompt sent while another boss works), `tool`
/// (a tool call completed; value = count, default 1), `defeat`, `clear` (a workflow phase cleared) and `read` (value =
/// credited seconds, no boss).
pub const SIGNAL_KINDS: [&str; 9] = ["wait", "unwait", "prompt", "answer", "juggle", "tool", "defeat", "clear", "read"];

/// One raw fact about a round. The fold derives every value from these, so the same list always scores the same.
#[derive(Debug, Clone, PartialEq)]
pub struct Signal {
    pub at: i64,
    pub kind: String,
    pub boss: Option<String>,
    pub value: Option<String>,
}

impl Signal {
    pub fn new(at: i64, kind: &str, boss: Option<&str>, value: Option<&str>) -> Self {
        Signal { at, kind: kind.into(), boss: boss.map(Into::into), value: value.map(Into::into) }
    }
}

/// The multiplier of a meter value.
pub fn tier(meter: f64) -> f64 {
    TIER_MULTS[TIER_BOUNDS.iter().filter(|&&b| meter >= b).count()]
}

/// Steering value of a prompt: 0 for a repeat of the last one to that boss, a lazy word is worth little, else
/// substance with diminishing returns.
pub fn steering(text: &str, last: Option<&str>) -> f64 {
    let t = text.trim().to_lowercase();
    if last == Some(t.as_str()) {
        0.0
    } else if LAZY_WORDS.contains(&t.as_str()) {
        STEER_LAZY
    } else {
        STEER_CAP.min(STEER_PER_ROOT_WORD * (t.split_whitespace().count() as f64).sqrt())
    }
}

/// Unblocking value for a boss that waited `wait_s` seconds.
pub fn unblocking(wait_s: f64) -> f64 {
    UNBLOCK_GAIN * (-wait_s.max(0.0) / UNBLOCK_DECAY_S).exp()
}

#[derive(Debug, Clone, PartialEq)]
pub struct Fold {
    pub meter: f64,
    /// Sum of the tier multiplier sampled once per second.
    pub tier_sum: f64,
    pub seconds: i64,
    pub defeated: BTreeSet<String>,
}

impl Fold {
    /// Time-weighted average tier; 1 before the first second.
    pub fn avg_tier(&self) -> f64 {
        if self.seconds > 0 {
            self.tier_sum / self.seconds as f64
        } else {
            1.0
        }
    }
}

/// Fold state: the public result plus who waits since when and the last prompt per boss.
struct State<'a> {
    f: Fold,
    waiting: BTreeMap<&'a str, i64>,
    last: BTreeMap<&'a str, String>,
}

impl<'a> State<'a> {
    fn add(&mut self, v: f64) {
        self.f.meter = (self.f.meter + v).clamp(0.0, METER_MAX);
    }

    fn unblock(&mut self, boss: &'a str, at: i64) {
        if let Some(since) = self.waiting.remove(boss) {
            self.add(unblocking((at - since) as f64 / 1000.0));
        }
    }

    fn apply(&mut self, s: &'a Signal) {
        let boss = s.boss.as_deref().unwrap_or("");
        let num = |default: f64| s.value.as_deref().and_then(|v| v.parse::<f64>().ok()).unwrap_or(default).max(0.0);
        match s.kind.as_str() {
            "wait" => {
                self.waiting.entry(boss).or_insert(s.at);
            }
            "unwait" => {
                self.waiting.remove(boss);
            }
            "prompt" => {
                self.unblock(boss, s.at);
                let text = s.value.as_deref().unwrap_or("");
                let v = steering(text, self.last.get(boss).map(String::as_str));
                self.add(v);
                self.last.insert(boss, text.trim().to_lowercase());
            }
            "answer" => {
                self.unblock(boss, s.at);
                self.add(ANSWER_GAIN);
            }
            "juggle" => self.add(JUGGLE_GAIN),
            "tool" => self.add(TOOL_GAIN * num(1.0)),
            "defeat" => {
                self.waiting.remove(boss);
                self.f.defeated.insert(boss.to_string());
                self.add(DEFEAT_GAIN);
            }
            "clear" => self.add(CLEAR_GAIN),
            "read" => self.add(READ_GAIN_PER_S * num(0.0)),
            _ => {}
        }
    }
}

/// Replays a round from `start` to `now` in one-second steps: the meter decays, neglect drains it, the signals of
/// that second apply, then the tier is sampled. Signals later than `now` are ignored.
pub fn fold(start: i64, signals: &[Signal], now: i64) -> Fold {
    let mut sig: Vec<&Signal> = signals.iter().filter(|s| s.at <= now).collect();
    sig.sort_by_key(|s| s.at);
    let f = Fold { meter: METER_START, tier_sum: 0.0, seconds: 0, defeated: BTreeSet::new() };
    let mut st = State { f, waiting: BTreeMap::new(), last: BTreeMap::new() };
    let decay = 0.5f64.powf(1.0 / METER_HALF_LIFE_S);
    let mut i = 0;
    for k in 1..=((now - start) / 1000).max(0) {
        let t = start + k * 1000;
        st.f.meter *= decay;
        let neglected = st.waiting.values().filter(|&&since| t - since > NEGLECT_AFTER_S * 1000).count();
        st.add(-NEGLECT_PER_S * neglected as f64);
        while i < sig.len() && sig[i].at <= t {
            st.apply(sig[i]);
            i += 1;
        }
        st.f.tier_sum += tier(st.f.meter);
        st.f.seconds += 1;
    }
    for s in &sig[i..] {
        st.apply(s);
    }
    st.f
}

/// The meter of a round started at `start`, at `now`.
pub fn meter(start: i64, signals: &[Signal], now: i64) -> f64 {
    fold(start, signals, now).meter
}

// ---- round and prep XP -------------------------------------------------------------------------------------

pub const XP_PER_MINUTE: f64 = 2.0;
pub const BOUNTY_CLAUDE: f64 = 40.0;
pub const BOUNTY_SOLO: f64 = 25.0;
pub const OBJECTIVES_MULT: f64 = 1.25;
pub const SWEEP_PER_BOSS: f64 = 0.25;
pub const ABANDONED_COMPLETION: f64 = 0.2;
/// An abandoned round shorter than this earns nothing from the round itself.
pub const ABANDONED_MIN_MINUTES: f64 = 5.0;
pub const PREP_MINUTE_CAP: f64 = 10.0;
pub const PREP_SUBTASK_XP: f64 = 5.0;
pub const PREP_GROOMED_XP: f64 = 10.0;
pub const PREP_CHAINED_XP: f64 = 15.0;

/// A boss of a round's lineup.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Boss {
    pub solo: bool,
    pub objectives: bool,
    pub defeated: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RoundScore {
    pub total: i64,
    pub minutes: f64,
    pub base: f64,
    pub bounties: f64,
    pub combo: f64,
    pub sweep: f64,
    pub completion: f64,
    pub prep: i64,
}

/// round(((2·min(planned, elapsed) + bounties) · avg tier · sweep · completion) + prep)
pub fn round_xp(
    planned_min: f64,
    elapsed_min: f64,
    lineup: &[Boss],
    avg_tier: f64,
    completed: bool,
    prep: i64,
) -> RoundScore {
    let minutes = planned_min.min(elapsed_min).max(0.0);
    let base = XP_PER_MINUTE * minutes;
    let bounties: f64 = lineup
        .iter()
        .filter(|b| b.defeated)
        .map(|b| if b.solo { BOUNTY_SOLO } else { BOUNTY_CLAUDE } * if b.objectives { OBJECTIVES_MULT } else { 1.0 })
        .sum();
    let sweep = if !lineup.is_empty() && lineup.iter().all(|b| b.defeated) {
        1.0 + SWEEP_PER_BOSS * lineup.len() as f64
    } else {
        1.0
    };
    let completion = if completed {
        1.0
    } else if elapsed_min < ABANDONED_MIN_MINUTES {
        0.0
    } else {
        ABANDONED_COMPLETION
    };
    let total = ((base + bounties) * avg_tier * sweep * completion + prep as f64).round() as i64;
    RoundScore { total, minutes, base, bounties, combo: avg_tier, sweep, completion, prep }
}

/// Prep XP: one per active prep minute (capped), plus accepted subtasks, groomed tickets and chained quests.
pub fn prep_xp(minutes: f64, subtasks: i64, groomed: i64, chained: i64) -> i64 {
    (minutes.clamp(0.0, PREP_MINUTE_CAP)
        + subtasks as f64 * PREP_SUBTASK_XP
        + groomed as f64 * PREP_GROOMED_XP
        + chained as f64 * PREP_CHAINED_XP)
        .round() as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(s: &str) -> NaiveDate {
        s.parse().unwrap()
    }

    #[test]
    fn a_quick_task_pays_less_than_a_round_boss() {
        assert!(((ITEM_XP + QUICK_XP) as f64) < BOUNTY_CLAUDE);
    }

    #[test]
    fn levels_start_at_0_100_300() {
        assert_eq!(level(0), (1, 0, 100));
        assert_eq!(level(99), (1, 99, 100));
        assert_eq!(level(100), (2, 0, 200));
        assert_eq!(level(299), (2, 199, 200));
        assert_eq!(level(300), (3, 0, 300));
        assert_eq!(level(-5), (1, 0, 100));
    }

    #[test]
    fn streak_survives_an_unstarted_today_and_breaks_on_a_gap() {
        let days: BTreeSet<_> = ["2026-11-28", "2026-11-29", "2026-11-30", "2026-12-01"].iter().map(|s| d(s)).collect();
        assert_eq!(streak(&days, d("2026-12-01")), 4);
        assert_eq!(streak(&days, d("2026-12-02")), 4, "today not started yet");
        assert_eq!(streak(&days, d("2026-12-03")), 0, "a whole day missed");
        assert_eq!(streak(&BTreeSet::new(), d("2026-12-03")), 0);
    }

    #[test]
    fn streak_counts_calendar_days_across_a_dst_change() {
        // 2026-10-25 has 25 hours in Europe; dates, not 24 h steps, decide
        let days: BTreeSet<_> = ["2026-10-24", "2026-10-25", "2026-10-26"].iter().map(|s| d(s)).collect();
        assert_eq!(streak(&days, d("2026-10-26")), 3);
        assert_eq!(best_streak(&days), 3);
    }

    #[test]
    fn best_streak_is_the_longest_run() {
        let days: BTreeSet<_> =
            ["2026-01-01", "2026-01-02", "2026-01-05", "2026-01-06", "2026-01-07"].iter().map(|s| d(s)).collect();
        assert_eq!(best_streak(&days), 3);
        assert_eq!(best_streak(&BTreeSet::new()), 0);
    }

    const S: i64 = 1000;

    fn sig(at_s: i64, kind: &str, boss: &str, value: Option<&str>) -> Signal {
        Signal::new(at_s * S, kind, Some(boss), value)
    }

    fn near(a: f64, b: f64) {
        assert!((a - b).abs() < 1e-9, "{a} != {b}");
    }

    fn boss(solo: bool, objectives: bool, defeated: bool) -> Boss {
        Boss { solo, objectives, defeated }
    }

    #[test]
    fn tiers_change_exactly_at_their_boundaries() {
        for (m, t) in
            [(0.0, 1.0), (0.499, 1.0), (0.5, 1.5), (0.999, 1.5), (1.0, 2.0), (1.599, 2.0), (1.6, 3.0), (2.2, 3.0)]
        {
            assert_eq!(tier(m), t, "meter {m}");
        }
    }

    #[test]
    fn the_meter_starts_at_a_third_and_halves_every_180_seconds() {
        near(meter(0, &[], 0), 0.3);
        near(meter(0, &[], 180 * S), 0.15);
        near(meter(0, &[], 360 * S), 0.075);
    }

    #[test]
    fn the_meter_is_clamped_at_both_ends() {
        let many: Vec<_> = (0..40).map(|i| Signal::new(0, "defeat", Some(&format!("B-{i}")), None)).collect();
        near(meter(0, &many, 0), METER_MAX);
        // neglect cannot push it below zero
        let m = meter(0, &[sig(0, "wait", "A-1", None)], 3000 * S);
        assert!((0.0..1e-9).contains(&m), "{m}");
    }

    #[test]
    fn unblocking_is_worth_more_the_faster_you_answer() {
        near(unblocking(0.0), 0.35);
        near(unblocking(90.0), 0.35 * (-1.0f64).exp());
        // 10 s of waiting: the answer is worth the unblock bonus of that wait, on top of the permission value
        let decayed = 0.3 * 0.5f64.powf(20.0 / 180.0);
        let m = meter(0, &[sig(10, "wait", "A", None), sig(20, "answer", "A", None)], 20 * S);
        near(m, decayed + unblocking(10.0) + 0.03);
        let slow = meter(0, &[sig(10, "wait", "A", None), sig(100, "answer", "A", None)], 100 * S);
        near(slow - 0.3 * 0.5f64.powf(100.0 / 180.0), unblocking(90.0) + 0.03);
        // a prompt unblocks too, once: the wait is spent
        let f = fold(
            0,
            &[sig(0, "wait", "A", None), sig(0, "prompt", "A", Some("ok")), sig(0, "prompt", "A", Some("go"))],
            0,
        );
        near(f.meter, 0.3 + 0.35 + 0.03 + 0.03);
    }

    #[test]
    fn steering_scores_repeats_zero_lazy_replies_little_and_substance_with_a_cap() {
        near(steering("do it", None), 0.03);
        near(steering("  OK ", None), 0.03);
        near(steering("add a test for the empty case", None), 0.04 * 7f64.sqrt());
        near(steering(&"word ".repeat(100), None), 0.25);
        near(steering("add a test for the empty case", Some("add a test for the empty case")), 0.0);
        near(steering("ok", Some("ok")), 0.0);
        // the repeat is per boss and compares the last prompt
        let f = fold(
            0,
            &[
                sig(0, "prompt", "A", Some("fix it please")),
                sig(0, "prompt", "A", Some("Fix it please")),
                sig(0, "prompt", "B", Some("fix it please")),
            ],
            0,
        );
        near(f.meter, 0.3 + 2.0 * 0.04 * 3f64.sqrt());
    }

    #[test]
    fn each_signal_has_its_value() {
        let at = |k: &str, v: Option<&str>| meter(0, &[sig(0, k, "A", v)], 0) - 0.3;
        near(at("answer", None), 0.03);
        near(at("juggle", None), 0.08);
        near(at("tool", None), 0.01);
        near(at("tool", Some("3")), 0.03);
        near(at("defeat", None), 0.3);
        near(at("clear", None), CLEAR_GAIN);
        near(meter(0, &[Signal::new(0, "read", None, Some("10"))], 0) - 0.3, 0.04);
        near(at("wait", None), 0.0);
    }

    #[test]
    fn neglect_drains_only_after_120_seconds_per_waiting_boss() {
        let one = [sig(0, "wait", "A", None)];
        let plain = |t: i64| 0.3 * 0.5f64.powf(t as f64 / 180.0);
        near(meter(0, &one, 120 * S), plain(120));
        // second 121 is the first with a wait over 120 s
        let m121 = meter(0, &one, 121 * S);
        near(m121, plain(121) - NEGLECT_PER_S);
        let two = [sig(0, "wait", "A", None), sig(0, "wait", "B", None)];
        let m121b = meter(0, &two, 121 * S);
        near(m121b, plain(121) - 2.0 * NEGLECT_PER_S);
        // a boss that was answered stops draining
        let answered = [sig(0, "wait", "A", None), sig(100, "prompt", "A", Some("ok"))];
        assert!(meter(0, &answered, 300 * S) > meter(0, &one, 300 * S));
    }

    #[test]
    fn the_average_tier_is_sampled_once_per_second() {
        // 0.3 decays but stays under 0.5: tier 1 throughout
        let f = fold(0, &[], 60 * S);
        assert_eq!((f.seconds, f.avg_tier()), (60, 1.0));
        // a defeat in second 30 lifts 0.27 to about 0.57 (tier 1.5): samples 30..=60 are tier 1.5
        let f = fold(0, &[sig(30, "defeat", "A", None)], 60 * S);
        assert_eq!(f.seconds, 60);
        assert!((f.avg_tier() - (29.0 + 31.0 * 1.5) / 60.0).abs() < 1e-9, "{}", f.avg_tier());
        assert_eq!(fold(0, &[], 0).avg_tier(), 1.0);
        assert!(f.defeated.contains("A"));
    }

    #[test]
    fn signals_after_now_are_ignored() {
        near(meter(0, &[sig(50, "defeat", "A", None)], 10 * S), 0.3 * 0.5f64.powf(10.0 / 180.0));
    }

    #[test]
    fn round_xp_full_sweep_multiplies_by_one_plus_a_quarter_per_boss() {
        let r = round_xp(25.0, 25.0, &[boss(false, false, true), boss(true, false, true)], 2.0, true, 0);
        // (50 + 40 + 25) · 2 · 1.5
        assert_eq!((r.total, r.sweep, r.bounties), (345, 1.5, 65.0));
    }

    #[test]
    fn round_xp_partial_lineup_has_no_sweep_and_only_defeated_bounties() {
        let r = round_xp(25.0, 25.0, &[boss(false, false, true), boss(false, false, false)], 1.5, true, 0);
        assert_eq!((r.total, r.sweep), (((50.0 + 40.0) * 1.5f64).round() as i64, 1.0));
        let empty = round_xp(25.0, 25.0, &[], 1.0, true, 0);
        assert_eq!((empty.total, empty.sweep), (50, 1.0), "an empty lineup is never a sweep");
    }

    #[test]
    fn round_xp_uses_the_shorter_of_planned_and_elapsed() {
        assert_eq!(round_xp(25.0, 10.0, &[], 1.0, true, 0).total, 20);
        assert_eq!(round_xp(25.0, 40.0, &[], 1.0, true, 0).total, 50);
    }

    #[test]
    fn round_xp_abandoned_pays_a_fifth_from_five_minutes_and_nothing_before() {
        assert_eq!(round_xp(25.0, 4.0, &[], 1.0, false, 0).total, 0);
        assert_eq!(round_xp(25.0, 6.0, &[], 1.0, false, 0).total, (12.0f64 * 0.2).round() as i64);
        assert_eq!(round_xp(25.0, 5.0, &[], 3.0, false, 0).total, (10.0f64 * 3.0 * 0.2).round() as i64);
        // prep still lands in an abandoned round
        assert_eq!(round_xp(25.0, 4.0, &[], 1.0, false, 7).total, 7);
    }

    #[test]
    fn round_xp_grooming_pays_a_quarter_more_bounty() {
        let r = round_xp(25.0, 25.0, &[boss(false, true, true), boss(true, true, false)], 1.0, true, 0);
        assert_eq!((r.bounties, r.total), (50.0, 100));
        let r = round_xp(25.0, 25.0, &[boss(true, true, true)], 1.0, true, 0);
        assert_eq!(r.bounties, 25.0 * 1.25);
    }

    #[test]
    fn prep_xp_adds_after_the_multipliers() {
        let prep = prep_xp(12.0, 2, 1, 1);
        assert_eq!(prep, 10 + 10 + 10 + 15);
        let r = round_xp(25.0, 25.0, &[], 3.0, true, prep);
        assert_eq!(r.total, 150 + 45, "prep is not multiplied");
        assert_eq!(prep_xp(3.0, 0, 0, 0), 3);
        assert_eq!(prep_xp(-4.0, 0, 0, 0), 0);
    }
}
