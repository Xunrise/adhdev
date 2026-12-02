//! Pure scoring rules: no IO and no clock. Every tuned number is a named constant.
use chrono::{Days, NaiveDate};
use std::collections::BTreeSet;

/// XP for finishing an item (a ticket or an external commitment).
pub const ITEM_XP: i64 = 10;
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

#[cfg(test)]
mod tests {
    use super::*;

    fn d(s: &str) -> NaiveDate {
        s.parse().unwrap()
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
}
