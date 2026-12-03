//! The XP ledger. Every award is a row; undo deletes the rows of a ref. Kinds: `item`, `quick`, `focus`, `round`, `prep`.
use crate::score::{ITEM_XP, QUICK_XP};
use crate::util::{iso_from_ms, ms_from_iso, now_iso};
use anyhow::Result;
use chrono::NaiveDate;
use rusqlite::{params, Connection};
use serde_json::Value;
use std::collections::BTreeMap;

pub fn award_at(conn: &Connection, at: &str, kind: &str, r: &str, amount: i64, detail: &str) -> Result<()> {
    conn.execute("INSERT INTO xp(at,kind,ref,amount,detail) VALUES(?,?,?,?,?)", params![at, kind, r, amount, detail])?;
    Ok(())
}

pub fn award(conn: &Connection, kind: &str, r: &str, amount: i64, detail: &str) -> Result<()> {
    award_at(conn, &now_iso(), kind, r, amount, detail)
}

/// Item XP, once per ref: closing, reopening through plain edits and closing again does not pay twice.
/// Undo (`revoke`) makes the ref payable again.
pub fn award_item(conn: &Connection, at: &str, r: &str, title: &str) -> Result<bool> {
    let paid: bool =
        conn.query_row("SELECT EXISTS(SELECT 1 FROM xp WHERE kind='item' AND ref=?)", [r], |x| x.get(0))?;
    if !paid {
        award_at(conn, at, "item", r, ITEM_XP, title)?;
    }
    Ok(!paid)
}

/// Quick-task XP for cockpit ticket `key`, once: paid when it had a Claude session and was never in a round's
/// lineup (a round pays for its bosses itself). Shares the item's ref so `revoke` takes both back.
pub fn award_quick(conn: &Connection, at: &str, key: &str, title: &str) -> Result<bool> {
    let r = format!("cockpit:{key}");
    let due: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM acp_sessions WHERE key=?1)
           AND NOT EXISTS(SELECT 1 FROM rounds, json_each(rounds.lineup) b WHERE json_extract(b.value,'$.key')=?1)
           AND NOT EXISTS(SELECT 1 FROM xp WHERE kind='quick' AND ref=?2)",
        params![key, r],
        |x| x.get(0),
    )?;
    if due {
        award_at(conn, at, "quick", &r, QUICK_XP, title)?;
    }
    Ok(due)
}

/// Removes everything awarded for `r` and returns how much that was.
pub fn revoke(conn: &Connection, r: &str) -> Result<i64> {
    let sum: i64 = conn.query_row("SELECT COALESCE(SUM(amount),0) FROM xp WHERE ref=?", [r], |x| x.get(0))?;
    conn.execute("DELETE FROM xp WHERE ref=?", [r])?;
    Ok(sum)
}

pub fn total(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row("SELECT COALESCE(SUM(amount),0) FROM xp", [], |r| r.get(0))?)
}

#[derive(Debug, Default, PartialEq)]
pub struct Day {
    pub xp: i64,
    pub items: i64,
    pub focus: i64,
}

/// Ledger totals per local calendar day.
pub fn by_day(conn: &Connection) -> Result<BTreeMap<NaiveDate, Day>> {
    let mut out: BTreeMap<NaiveDate, Day> = BTreeMap::new();
    let mut st = conn.prepare("SELECT at, kind, amount FROM xp")?;
    let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, i64>(2)?)))?;
    for r in rows {
        let (at, kind, amount) = r?;
        let Some(ms) = ms_from_iso(&at) else { continue };
        let d = out.entry(crate::util::local_day(ms)).or_default();
        d.xp += amount;
        d.items += (kind == "item") as i64;
        d.focus += matches!(kind.as_str(), "focus" | "round") as i64;
    }
    Ok(out)
}

/// Ledger rows with `from_ms <= at < to_ms`, oldest first, as `{at, kind, ref, xp, title}`.
pub fn log(conn: &Connection, from_ms: i64, to_ms: i64) -> Result<Vec<Value>> {
    crate::db::rows(
        conn,
        "SELECT at, kind, ref, amount AS xp, detail AS title FROM xp WHERE at >= ? AND at < ? ORDER BY at, id",
        params![iso_from_ms(from_ms), iso_from_ms(to_ms)],
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;

    #[test]
    fn items_pay_once_and_undo_revokes() {
        let (_d, c) = temp_db();
        assert!(award_item(&c, "2026-12-01T10:00:00.000Z", "cockpit:A-1", "t").unwrap());
        assert!(!award_item(&c, "2026-12-01T11:00:00.000Z", "cockpit:A-1", "t").unwrap());
        award(&c, "focus", "focus:1", 25, "").unwrap();
        assert_eq!(total(&c).unwrap(), 35);
        assert_eq!(revoke(&c, "cockpit:A-1").unwrap(), 10);
        assert_eq!(total(&c).unwrap(), 25);
        assert!(award_item(&c, "2026-12-01T12:00:00.000Z", "cockpit:A-1", "t").unwrap(), "payable again after undo");
    }

    #[test]
    fn by_day_and_log_group_the_ledger() {
        let (_d, c) = temp_db();
        // noon UTC stays on the same local date in every zone but +13/+14 and -12; use two days apart
        award_at(&c, "2026-12-01T12:00:00.000Z", "item", "a:1", 10, "one").unwrap();
        award_at(&c, "2026-12-01T12:30:00.000Z", "focus", "focus:1", 25, "").unwrap();
        award_at(&c, "2026-12-03T12:00:00.000Z", "item", "a:2", 10, "two").unwrap();
        let days = by_day(&c).unwrap();
        assert_eq!(days.len(), 2);
        let first = days.values().next().unwrap();
        assert_eq!(*first, Day { xp: 35, items: 1, focus: 1 });
        let from = ms_from_iso("2026-12-02T00:00:00Z").unwrap();
        let l = log(&c, from, from + 3 * 86_400_000).unwrap();
        assert_eq!(l.len(), 1);
        assert_eq!((l[0]["title"].as_str(), l[0]["xp"].as_i64()), (Some("two"), Some(10)));
    }
}
