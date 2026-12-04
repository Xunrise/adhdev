//! Pomodoro blocks and rounds. A round is a focus block fought against a lineup of bosses: the daemon records the
//! signals it sees, and the round's XP is computed from them when the round finishes, so the result does not depend
//! on any app being open. The daemon's 1 s tick completes expired blocks (`tick`).
use crate::score::{self, Boss, Signal};
use crate::util::{iso_from_ms, local_day, ms_from_iso, NotFound};
use crate::xp;
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension, Transaction, TransactionBehavior};
use serde_json::{json, Value};
use std::collections::BTreeMap;

pub const BREAK_MIN: i64 = 5;
pub const LONG_BREAK_MIN: i64 = 15;
/// Every n-th completed focus block of the local day earns the long break.
pub const LONG_BREAK_EVERY: usize = 4;
pub const MAX_PLANNED_MIN: i64 = 24 * 60;
pub const KINDS: [&str; 2] = ["focus", "break"];

/// Immediate, so two writers (a tool call and the tick) cannot both close the same block.
fn txn(conn: &Connection) -> Result<Transaction<'_>> {
    Ok(Transaction::new_unchecked(conn, TransactionBehavior::Immediate)?)
}

struct Block {
    id: i64,
    r#ref: Option<String>,
    kind: String,
    planned_min: i64,
    started: i64,
}

fn block_from(r: &rusqlite::Row) -> rusqlite::Result<Block> {
    Ok(Block {
        id: r.get(0)?,
        r#ref: r.get(1)?,
        kind: r.get(2)?,
        planned_min: r.get(3)?,
        started: ms_from_iso(&r.get::<_, String>(4)?).unwrap_or(0),
    })
}

fn open_block(conn: &Connection) -> Result<Option<Block>> {
    Ok(conn
        .query_row(
            "SELECT id, ref, kind, planned_min, started FROM focus WHERE ended IS NULL ORDER BY id DESC LIMIT 1",
            [],
            block_from,
        )
        .optional()?)
}

fn check_planned(planned_min: i64) -> Result<()> {
    if !(1..=MAX_PLANNED_MIN).contains(&planned_min) {
        bail!("planned_min must be between 1 and {MAX_PLANNED_MIN}");
    }
    Ok(())
}

fn block_json(b: &Block, now: i64, live: bool) -> Value {
    let mut v = json!({
        "id": b.id, "ref": b.r#ref, "kind": b.kind, "planned_min": b.planned_min, "started": iso_from_ms(b.started),
    });
    if live {
        v["remaining_s"] = (b.planned_min * 60 - (now - b.started) / 1000).max(0).into();
    }
    v
}

/// The break offered after a completed focus block that ended at `ended`: 15 minutes after every 4th completed
/// focus block of that local day (counting this one), 5 otherwise.
fn break_for(conn: &Connection, ended: i64) -> Result<i64> {
    let day = local_day(ended);
    let from = iso_from_ms(ended - 2 * 86_400_000);
    let mut st = conn.prepare("SELECT ended FROM focus WHERE kind='focus' AND outcome='completed' AND ended >= ?")?;
    let n = st
        .query_map([from], |r| r.get::<_, String>(0))?
        .filter_map(|e| ms_from_iso(&e.ok()?))
        .filter(|&e| local_day(e) == day && e <= ended)
        .count();
    Ok(if n > 0 && n % LONG_BREAK_EVERY == 0 { LONG_BREAK_MIN } else { BREAK_MIN })
}

/// Ends `b` (and its round, if it has one) at `ended`. `outcome` is completed, abandoned or superseded; a round of a
/// block that did not complete is abandoned. A completed focus block outside a round earns the flat XP.
fn close(tx: &Connection, b: &Block, ended: i64, outcome: &str) -> Result<Value> {
    tx.execute("UPDATE focus SET ended=?, outcome=? WHERE id=?", params![iso_from_ms(ended), outcome, b.id])?;
    let completed = outcome == "completed";
    let round: Option<i64> =
        tx.query_row("SELECT id FROM rounds WHERE focus_id=? AND ended IS NULL", [b.id], |r| r.get(0)).optional()?;
    let round = match round {
        Some(id) => Some(finish_round(tx, id, b, ended, if completed { "completed" } else { "abandoned" })?),
        None => {
            if completed && b.kind == "focus" {
                let detail = b.r#ref.clone().unwrap_or_else(|| "focus block".into());
                xp::award_at(
                    tx,
                    &iso_from_ms(ended),
                    "focus",
                    &format!("focus:{}", b.id),
                    score::FOCUS_BLOCK_XP,
                    &detail,
                )?;
            }
            None
        }
    };
    let offer = (completed && b.kind == "focus").then(|| break_for(tx, ended)).transpose()?;
    Ok(json!({
        "id": b.id, "kind": b.kind, "ref": b.r#ref, "outcome": outcome, "ended": iso_from_ms(ended),
        "xp": round.as_ref().map_or(
            if completed && b.kind == "focus" { score::FOCUS_BLOCK_XP } else { 0 },
            |r| r["xp"].as_i64().unwrap_or(0)),
        "break_min": offer, "round": round,
    }))
}

/// Starts a block and supersedes the open one. Returns the new block and what it superseded.
pub fn start(conn: &Connection, now: i64, kind: &str, planned_min: i64, r: Option<&str>) -> Result<Value> {
    let tx = txn(conn)?;
    let v = start_in(&tx, now, kind, planned_min, r)?;
    tx.commit()?;
    Ok(v.0)
}

fn start_in(tx: &Connection, now: i64, kind: &str, planned_min: i64, r: Option<&str>) -> Result<(Value, i64)> {
    if !KINDS.contains(&kind) {
        bail!("kind must be one of {}", KINDS.join("|"));
    }
    check_planned(planned_min)?;
    let superseded = open_block(tx)?.map(|b| close(tx, &b, now, "superseded")).transpose()?;
    tx.execute(
        "INSERT INTO focus(ref, kind, planned_min, started) VALUES(?,?,?,?)",
        params![r.filter(|r| !r.is_empty()), kind, planned_min, iso_from_ms(now)],
    )?;
    let id = tx.last_insert_rowid();
    let b = open_block(tx)?.ok_or_else(|| anyhow!("block vanished"))?;
    let mut v = block_json(&b, now, true);
    v["superseded"] = superseded.into();
    Ok((v, id))
}

/// Changes the planned length of the open block (at least one minute).
pub fn adjust(conn: &Connection, now: i64, planned_min: i64) -> Result<Value> {
    check_planned(planned_min)?;
    let tx = txn(conn)?;
    let b = open_block(&tx)?.ok_or_else(|| NotFound("no active focus block".into()))?;
    tx.execute("UPDATE focus SET planned_min=? WHERE id=?", params![planned_min, b.id])?;
    let b = Block { planned_min, ..b };
    tx.commit()?;
    Ok(block_json(&b, now, true))
}

/// Ends the open block as completed or abandoned. A completed focus block returns the break on offer.
pub fn stop(conn: &Connection, now: i64, outcome: &str) -> Result<Value> {
    if !["completed", "abandoned"].contains(&outcome) {
        bail!("outcome must be completed or abandoned");
    }
    let tx = txn(conn)?;
    let b = open_block(&tx)?.ok_or_else(|| NotFound("no active focus block".into()))?;
    let v = close(&tx, &b, now, outcome)?;
    tx.commit()?;
    Ok(v)
}

/// Completes the open block when its time is up, at the moment it was due. Returns what it closed.
pub fn tick(conn: &Connection, now: i64) -> Result<Option<Value>> {
    let Some(b) = open_block(conn)? else { return Ok(None) };
    let due = b.started + b.planned_min * 60_000;
    if now < due {
        return Ok(None);
    }
    let tx = txn(conn)?;
    // re-read under the write lock: a tool call may have closed it meanwhile
    let Some(b) = open_block(&tx)?.filter(|b| now >= b.started + b.planned_min * 60_000) else { return Ok(None) };
    let v = close(&tx, &b, b.started + b.planned_min * 60_000, "completed")?;
    tx.commit()?;
    Ok(Some(v))
}

/// Ended blocks, newest first.
pub fn history(conn: &Connection, limit: i64) -> Result<Vec<Value>> {
    crate::db::rows(
        conn,
        "SELECT f.id, f.ref, f.kind, f.planned_min, f.started, f.ended, f.outcome,
           (SELECT r.id FROM rounds r WHERE r.focus_id = f.id) AS round,
           (SELECT COALESCE(SUM(amount),0) FROM xp WHERE ref = 'focus:' || f.id
              OR ref = 'round:' || (SELECT r.id FROM rounds r WHERE r.focus_id = f.id)) AS xp
         FROM focus f WHERE f.ended IS NOT NULL ORDER BY f.id DESC LIMIT ?",
        [limit.clamp(1, 1000)],
    )
}

// ---- rounds ------------------------------------------------------------------------------------------------

/// A boss of a lineup, as given to `round.start`.
#[derive(Debug, Clone, PartialEq)]
pub struct Lineup {
    pub key: String,
    /// Fought without a Claude session (bounty 25 instead of 40).
    pub solo: bool,
    /// Came with objectives (bounty ×1.25).
    pub objectives: bool,
}

/// `["KEY", {"key": "KEY", "solo": true, "objectives": true}, ...]`
pub fn parse_lineup(v: &Value) -> Result<Vec<Lineup>> {
    let arr = v.as_array().ok_or_else(|| anyhow!("lineup must be an array"))?;
    let mut out: Vec<Lineup> = vec![];
    for b in arr {
        let l = match b {
            Value::String(k) => Lineup { key: k.clone(), solo: false, objectives: false },
            Value::Object(_) => Lineup {
                key: b["key"].as_str().unwrap_or("").into(),
                solo: b["solo"].as_bool().unwrap_or(false),
                objectives: b["objectives"].as_bool().unwrap_or(false),
            },
            _ => bail!("lineup entries are keys or objects"),
        };
        if l.key.is_empty() || out.iter().any(|o| o.key == l.key) {
            bail!("lineup keys must be non-empty and unique");
        }
        out.push(l);
    }
    Ok(out)
}

fn lineup_json(l: &[Lineup]) -> Value {
    l.iter().map(|b| json!({"key": b.key, "solo": b.solo, "objectives": b.objectives})).collect()
}

/// Starts a focus block with a lineup (superseding the open block) and returns the round, live.
pub fn start_round(
    conn: &Connection,
    now: i64,
    planned_min: i64,
    lineup: &[Lineup],
    fight: Option<i64>,
    r: Option<&str>,
) -> Result<Value> {
    let tx = txn(conn)?;
    let (block, focus_id) = start_in(&tx, now, "focus", planned_min, r)?;
    tx.execute(
        "INSERT INTO rounds(focus_id, fight, lineup, started) VALUES(?,?,?,?)",
        params![focus_id, fight, lineup_json(lineup).to_string(), iso_from_ms(now)],
    )?;
    let id = tx.last_insert_rowid();
    tx.commit()?;
    let mut v = active_round(conn, now, true)?.ok_or_else(|| anyhow!("round vanished"))?;
    v["block"] = block;
    debug_assert_eq!(v["id"], id);
    Ok(v)
}

/// Records one raw fact on the active round; returns false when no round is running. Kinds and their fields are in
/// `score::SIGNAL_KINDS`. This is what the ACP host (and `round.read`) call; the meter and XP are derived later.
pub fn signal(conn: &Connection, at: i64, kind: &str, boss: Option<&str>, value: Option<&str>) -> Result<bool> {
    if !score::SIGNAL_KINDS.contains(&kind) {
        bail!("unknown signal {kind}");
    }
    let boss = boss.filter(|b| !b.is_empty());
    match kind {
        "read" => {
            if !value.and_then(|v| v.parse::<f64>().ok()).is_some_and(|s| s > 0.0) {
                bail!("read needs value: credited seconds > 0");
            }
        }
        "prompt" if value.is_none() => bail!("prompt needs value: the text sent"),
        _ => {}
    }
    if kind != "read" && boss.is_none() {
        bail!("{kind} needs a boss");
    }
    let Some(round) = conn
        .query_row("SELECT id FROM rounds WHERE ended IS NULL ORDER BY id DESC LIMIT 1", [], |r| r.get::<_, i64>(0))
        .optional()?
    else {
        return Ok(false);
    };
    conn.execute(
        "INSERT INTO round_signals(round, at, kind, boss, value) VALUES(?,?,?,?,?)",
        params![round, iso_from_ms(at), kind, boss, value],
    )?;
    Ok(true)
}

/// Records a signal for `boss` on the running round, when the boss is in its lineup (otherwise nothing).
pub fn signal_boss(conn: &Connection, at: i64, kind: &str, boss: &str, value: Option<&str>) -> Result<()> {
    let round = active_round(conn, 0, false)?;
    if round.is_some_and(|r| r["lineup"].as_array().is_some_and(|l| l.iter().any(|b| b["key"] == boss))) {
        signal(conn, at, kind, Some(boss), value)?;
    }
    Ok(())
}

fn signals(conn: &Connection, round: i64) -> Result<Vec<Signal>> {
    let mut st = conn.prepare("SELECT at, kind, boss, value FROM round_signals WHERE round=? ORDER BY rowid")?;
    let rows = st.query_map([round], |r| {
        Ok(Signal {
            at: ms_from_iso(&r.get::<_, String>(0)?).unwrap_or(0),
            kind: r.get(1)?,
            boss: r.get(2)?,
            value: r.get(3)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

fn lineup_of(conn: &Connection, round: i64) -> Result<(Vec<Lineup>, Option<i64>, i64)> {
    let (raw, fight, started): (String, Option<i64>, String) =
        conn.query_row("SELECT lineup, fight, started FROM rounds WHERE id=?", [round], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?))
        })?;
    Ok((parse_lineup(&serde_json::from_str(&raw)?)?, fight, ms_from_iso(&started).unwrap_or(0)))
}

/// Unbanked prep XP (ledger rows with ref `prep`).
fn pending_prep(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row("SELECT COALESCE(SUM(amount),0) FROM xp WHERE kind='prep' AND ref='prep'", [], |r| r.get(0))?)
}

/// Records prep work (reading the plan, accepting subtasks, grooming) in the ledger. It is banked into the next
/// round: that round's XP counts it (after the multipliers) and the ledger row of the round holds the rest.
pub fn prep(conn: &Connection, at: i64, minutes: f64, subtasks: i64, groomed: i64, chained: i64) -> Result<Value> {
    let amount = score::prep_xp(minutes, subtasks, groomed, chained);
    if amount > 0 {
        let detail = format!("prep: {minutes:.0} min, {subtasks} subtasks, {groomed} groomed, {chained} chained");
        xp::award_at(conn, &iso_from_ms(at), "prep", "prep", amount, &detail)?;
    }
    Ok(json!({"xp": amount, "pending": pending_prep(conn)?}))
}

/// The XP of each phase clear (ledger kind `phase`, ref `phase:KEY:<to>`) of a lineup boss between two instants.
fn clears_in(conn: &Connection, lineup: &[Lineup], from: i64, to: i64) -> Result<Vec<i64>> {
    let mut st = conn.prepare("SELECT ref, amount FROM xp WHERE kind='phase' AND at >= ? AND at <= ?")?;
    let rows =
        st.query_map([iso_from_ms(from), iso_from_ms(to)], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
    let mut out = vec![];
    for r in rows {
        let (r, amount) = r?;
        let key = r.strip_prefix("phase:").and_then(|k| k.rsplit_once(':')).map(|(k, _)| k);
        if lineup.iter().any(|l| Some(l.key.as_str()) == key) {
            out.push(amount);
        }
    }
    Ok(out)
}

/// Computes the round from its signals, stores it, writes the ledger and banks the pending prep.
fn finish_round(tx: &Connection, id: i64, b: &Block, ended: i64, outcome: &str) -> Result<Value> {
    let (lineup, _, started) = lineup_of(tx, id)?;
    let sig = signals(tx, id)?;
    let f = score::fold(started, &sig, ended);
    let bosses: Vec<Boss> = lineup
        .iter()
        .map(|l| Boss { solo: l.solo, objectives: l.objectives, defeated: f.defeated.contains(&l.key) })
        .collect();
    let prep = pending_prep(tx)?;
    let elapsed_min = (ended - started) as f64 / 60_000.0;
    let s = score::round_xp(b.planned_min as f64, elapsed_min, &bosses, f.avg_tier(), outcome == "completed", prep);
    let mut counts: BTreeMap<&str, i64> = BTreeMap::new();
    for g in &sig {
        *counts.entry(g.kind.as_str()).or_default() += 1;
    }
    let defeated: Vec<&str> = lineup.iter().filter(|l| f.defeated.contains(&l.key)).map(|l| l.key.as_str()).collect();
    // display only: the ledger already holds the XP of the phases the lineup cleared during the round
    let clears = clears_in(tx, &lineup, started, ended)?;
    let breakdown = json!({
        "clears": clears.len(), "clear_xp": clears.iter().sum::<i64>(),
        "minutes": s.minutes, "base": s.base, "bounties": s.bounties, "combo": s.combo, "sweep": s.sweep,
        "completion": s.completion, "prep": s.prep, "defeated": defeated,
        "lineup": lineup.iter().map(|l| &l.key).collect::<Vec<_>>(), "signals": counts,
    });
    tx.execute(
        "UPDATE rounds SET ended=?, outcome=?, xp=?, breakdown=? WHERE id=?",
        params![iso_from_ms(ended), outcome, s.total, breakdown.to_string(), id],
    )?;
    let own = s.total - prep;
    if own != 0 {
        let detail = format!("round: {} of {} defeated", defeated.len(), lineup.len());
        xp::award_at(tx, &iso_from_ms(ended), "round", &format!("round:{id}"), own, &detail)?;
    }
    tx.execute("UPDATE xp SET ref=? WHERE kind='prep' AND ref='prep'", [format!("prep:round:{id}")])?;
    Ok(json!({"id": id, "outcome": outcome, "xp": s.total, "breakdown": breakdown}))
}

/// Ends the active round with `outcome` (completed or abandoned); the daemon computes the XP from the signals.
pub fn finish(conn: &Connection, now: i64, outcome: &str) -> Result<Value> {
    if !["completed", "abandoned"].contains(&outcome) {
        bail!("outcome must be completed or abandoned");
    }
    let tx = txn(conn)?;
    let b = open_block(&tx)?.ok_or_else(|| NotFound("no active round".into()))?;
    let has: bool =
        tx.query_row("SELECT EXISTS(SELECT 1 FROM rounds WHERE focus_id=? AND ended IS NULL)", [b.id], |r| r.get(0))?;
    if !has {
        return Err(NotFound("no active round".into()).into());
    }
    let v = close(&tx, &b, now, outcome)?;
    tx.commit()?;
    Ok(v)
}

/// The running round: id, lineup, fight, started and, when `live`, the meter, tier and defeated bosses now.
pub fn active_round(conn: &Connection, now: i64, live: bool) -> Result<Option<Value>> {
    let Some(id) = conn
        .query_row("SELECT id FROM rounds WHERE ended IS NULL ORDER BY id DESC LIMIT 1", [], |r| r.get::<_, i64>(0))
        .optional()?
    else {
        return Ok(None);
    };
    let (lineup, fight, started) = lineup_of(conn, id)?;
    let mut v = json!({"id": id, "lineup": lineup_json(&lineup), "fight": fight, "started": iso_from_ms(started)});
    if live {
        let f = score::fold(started, &signals(conn, id)?, now);
        v["meter"] = f.meter.into();
        v["tier"] = score::tier(f.meter).into();
        v["defeated"] = f.defeated.into_iter().collect::<Vec<_>>().into();
    }
    Ok(Some(v))
}

/// For the board: `(focus, round)`. `focus` is `{active, last}`; `last` is the latest ended block with its break
/// offer. `live` adds the values that change every second (remaining time, meter, tier).
pub fn view(conn: &Connection, now: i64, live: bool) -> Result<(Value, Value)> {
    let active = open_block(conn)?.map(|b| block_json(&b, now, live));
    let last = conn
        .query_row(
            "SELECT id, ref, kind, planned_min, started, ended, outcome FROM focus WHERE ended IS NOT NULL ORDER BY id DESC LIMIT 1",
            [],
            |r| {
                Ok((block_from(r)?, r.get::<_, String>(5)?, r.get::<_, String>(6)?))
            },
        )
        .optional()?
        .map(|(b, ended, outcome)| -> Result<Value> {
            let offer = (outcome == "completed" && b.kind == "focus")
                .then(|| break_for(conn, ms_from_iso(&ended).unwrap_or(0)))
                .transpose()?;
            Ok(json!({"id": b.id, "kind": b.kind, "ref": b.r#ref, "outcome": outcome, "ended": ended, "break_min": offer}))
        })
        .transpose()?;
    Ok((json!({"active": active, "last": last}), active_round(conn, now, live)?.unwrap_or(Value::Null)))
}

/// Finished rounds, newest first, with their breakdown.
pub fn rounds(conn: &Connection, limit: i64) -> Result<Vec<Value>> {
    let mut out = crate::db::rows(
        conn,
        "SELECT id, focus_id, fight, lineup, started, ended, outcome, xp, breakdown FROM rounds WHERE ended IS NOT NULL
         ORDER BY id DESC LIMIT ?",
        [limit.clamp(1, 1000)],
    )?;
    for r in &mut out {
        for k in ["lineup", "breakdown"] {
            if let Some(parsed) = r[k].as_str().and_then(|s| serde_json::from_str::<Value>(s).ok()) {
                r[k] = parsed;
            }
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;
    use chrono::TimeZone;

    fn local_ms(h: u32, m: u32) -> i64 {
        chrono::Local.with_ymd_and_hms(2026, 12, 1, h, m, 0).unwrap().timestamp_millis()
    }

    const MIN: i64 = 60_000;

    fn lineup(keys: &[&str]) -> Vec<Lineup> {
        keys.iter().map(|k| Lineup { key: k.to_string(), solo: false, objectives: false }).collect()
    }

    fn total(c: &Connection) -> i64 {
        xp::total(c).unwrap()
    }

    #[test]
    fn a_new_block_supersedes_the_open_one() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        let a = start(&c, t, "focus", 25, Some("adhd:A-1")).unwrap();
        assert_eq!((a["planned_min"].as_i64(), a["remaining_s"].as_i64()), (Some(25), Some(1500)));
        let b = start(&c, t + 5 * MIN, "focus", 25, None).unwrap();
        assert_eq!(b["superseded"]["outcome"], "superseded");
        assert_eq!(b["superseded"]["xp"], 0, "a superseded block earns nothing");
        let h = history(&c, 10).unwrap();
        assert_eq!((h.len(), h[0]["outcome"].as_str()), (1, Some("superseded")));
        assert_eq!(total(&c), 0);
        assert!(start(&c, t, "nap", 5, None).is_err());
        assert!(start(&c, t, "focus", 0, None).is_err());
    }

    #[test]
    fn adjust_changes_the_planned_minutes_and_needs_a_block() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        assert!(adjust(&c, t, 10).unwrap_err().downcast_ref::<NotFound>().is_some());
        start(&c, t, "focus", 25, None).unwrap();
        let v = adjust(&c, t + MIN, 40).unwrap();
        assert_eq!((v["planned_min"].as_i64(), v["remaining_s"].as_i64()), (Some(40), Some(39 * 60)));
        assert!(adjust(&c, t, 0).is_err());
        assert_eq!(adjust(&c, t, 1).unwrap()["planned_min"], 1);
    }

    #[test]
    fn stop_completes_with_flat_xp_or_abandons_without() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start(&c, t, "focus", 25, Some("adhd:A-1")).unwrap();
        let v = stop(&c, t + 10 * MIN, "completed").unwrap();
        assert_eq!((v["xp"].as_i64(), v["break_min"].as_i64()), (Some(25), Some(5)));
        assert_eq!(total(&c), 25);
        start(&c, t + 20 * MIN, "focus", 25, None).unwrap();
        let v = stop(&c, t + 25 * MIN, "abandoned").unwrap();
        assert_eq!((v["xp"].as_i64(), v["break_min"].is_null()), (Some(0), true));
        assert_eq!(total(&c), 25);
        assert!(stop(&c, t, "completed").unwrap_err().downcast_ref::<NotFound>().is_some());
        start(&c, t, "focus", 25, None).unwrap();
        assert!(stop(&c, t, "superseded").is_err());
    }

    #[test]
    fn a_break_block_earns_nothing_and_offers_nothing() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start(&c, t, "break", 5, None).unwrap();
        let v = stop(&c, t + 5 * MIN, "completed").unwrap();
        assert_eq!((v["xp"].as_i64(), v["break_min"].is_null(), total(&c)), (Some(0), true, 0));
    }

    #[test]
    fn the_break_is_long_after_every_fourth_completed_block_of_the_day() {
        let (_d, c) = temp_db();
        let mut breaks = vec![];
        for i in 0..5 {
            let t = local_ms(8, 0) + i * 30 * MIN;
            start(&c, t, "focus", 25, None).unwrap();
            breaks.push(stop(&c, t + 25 * MIN, "completed").unwrap()["break_min"].as_i64().unwrap());
        }
        assert_eq!(breaks, [5, 5, 5, 15, 5]);
        // an abandoned block does not count, and the next day starts over
        let t = local_ms(8, 0) + 24 * 60 * MIN;
        start(&c, t, "focus", 25, None).unwrap();
        stop(&c, t + MIN, "abandoned").unwrap();
        start(&c, t + 30 * MIN, "focus", 25, None).unwrap();
        assert_eq!(stop(&c, t + 55 * MIN, "completed").unwrap()["break_min"], 5);
        let (f, _) = view(&c, t + 60 * MIN, true).unwrap();
        assert_eq!(f["last"]["break_min"], 5);
    }

    #[test]
    fn the_tick_completes_an_expired_block_at_its_due_time() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        assert!(tick(&c, t).unwrap().is_none());
        start(&c, t, "focus", 25, Some("adhd:A-1")).unwrap();
        assert!(tick(&c, t + 25 * MIN - 1).unwrap().is_none(), "not before");
        // the daemon slept through it: the block still ends when it was due
        let v = tick(&c, t + 40 * MIN).unwrap().unwrap();
        assert_eq!((v["outcome"].as_str(), v["xp"].as_i64()), (Some("completed"), Some(25)));
        assert_eq!(v["ended"], iso_from_ms(t + 25 * MIN));
        assert!(tick(&c, t + 41 * MIN).unwrap().is_none(), "closed once");
        assert_eq!(total(&c), 25);
    }

    #[test]
    fn a_round_finishes_with_xp_computed_from_the_recorded_signals() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        let r = start_round(&c, t, 25, &lineup(&["A-1", "A-2"]), None, None).unwrap();
        assert_eq!((r["lineup"].as_array().unwrap().len(), r["block"]["planned_min"].as_i64()), (2, Some(25)));
        assert!((r["meter"].as_f64().unwrap() - 0.3).abs() < 1e-9 && r["tier"] == 1.0);
        for (k, b) in [("defeat", "A-1"), ("defeat", "A-2")] {
            assert!(signal(&c, t + MIN, k, Some(b), None).unwrap());
        }
        let live = active_round(&c, t + MIN, true).unwrap().unwrap();
        assert_eq!(live["defeated"], json!(["A-1", "A-2"]));
        // two defeats put the meter at about 0.9: tier 1.5 from minute one
        let v = finish(&c, t + 25 * MIN, "completed").unwrap();
        let f = score::fold(
            t,
            &[Signal::new(t + MIN, "defeat", Some("A-1"), None), Signal::new(t + MIN, "defeat", Some("A-2"), None)],
            t + 25 * MIN,
        );
        let want = score::round_xp(
            25.0,
            25.0,
            &[Boss { solo: false, objectives: false, defeated: true }; 2],
            f.avg_tier(),
            true,
            0,
        );
        assert_eq!(v["xp"].as_i64(), Some(want.total));
        assert!(want.total > 2 * 25 + 80, "bounties, tier and sweep all count: {}", want.total);
        assert_eq!(v["round"]["breakdown"]["sweep"], 1.5);
        assert_eq!(total(&c), want.total);
        let kinds = crate::db::rows(&c, "SELECT kind, ref FROM xp", []).unwrap();
        assert_eq!(
            (kinds.len(), kinds[0]["kind"].as_str(), kinds[0]["ref"].as_str()),
            (1, Some("round"), Some("round:1"))
        );
        assert!(active_round(&c, t, true).unwrap().is_none());
        assert!(open_block(&c).unwrap().is_none(), "the block ended with the round");
        let rs = rounds(&c, 10).unwrap();
        assert_eq!(
            (rs[0]["xp"].as_i64(), rs[0]["breakdown"]["defeated"].as_array().map(Vec::len)),
            (Some(want.total), Some(2))
        );
        assert_eq!(history(&c, 10).unwrap()[0]["xp"], want.total);
        assert!(finish(&c, t, "completed").unwrap_err().downcast_ref::<NotFound>().is_some());
    }

    #[test]
    fn phase_clears_of_the_lineup_show_in_the_receipt_but_not_in_the_rounds_own_xp() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start_round(&c, t, 25, &lineup(&["A-1"]), None, None).unwrap();
        let paid = |at: i64, r: &str| xp::award_at(&c, &iso_from_ms(at), "phase", r, 60, "").unwrap();
        paid(t + MIN, "phase:A-1:spec");
        paid(t + 2 * MIN, "phase:A-1:plan");
        paid(t + 3 * MIN, "phase:B-2:spec"); // not in the lineup
        paid(t - MIN, "phase:A-1:proto"); // before the round
        signal(&c, t + MIN, "clear", Some("A-1"), None).unwrap();
        let v = finish(&c, t + 25 * MIN, "completed").unwrap();
        assert_eq!(
            (v["round"]["breakdown"]["clears"].as_i64(), v["round"]["breakdown"]["clear_xp"].as_i64()),
            (Some(2), Some(120))
        );
        let own: i64 = c.query_row("SELECT amount FROM xp WHERE kind='round'", [], |r| r.get(0)).unwrap();
        assert_eq!(v["xp"].as_i64(), Some(own), "the round's XP does not include the clears");
        assert_eq!(total(&c), own + 4 * 60);
        assert_eq!(rounds(&c, 1).unwrap()[0]["breakdown"]["clears"], 2);
    }

    #[test]
    fn an_abandoned_round_pays_a_fifth_after_five_minutes_and_nothing_before() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start_round(&c, t, 25, &lineup(&["A-1"]), None, None).unwrap();
        let v = finish(&c, t + 4 * MIN, "abandoned").unwrap();
        assert_eq!(v["xp"], 0);
        assert_eq!(total(&c), 0, "no zero row in the ledger");
        start_round(&c, t + 10 * MIN, 25, &lineup(&["A-1"]), None, None).unwrap();
        let v = stop(&c, t + 16 * MIN, "abandoned").unwrap();
        // 12 minutes of base at tier 1, a fifth of it
        assert_eq!(v["round"]["xp"], (12.0f64 * 0.2).round() as i64);
        assert_eq!(total(&c), 2);
    }

    #[test]
    fn a_round_whose_block_expires_completes_without_the_app() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start_round(&c, t, 10, &lineup(&["A-1"]), None, None).unwrap();
        signal(&c, t + MIN, "defeat", Some("A-1"), None).unwrap();
        let v = tick(&c, t + 11 * MIN).unwrap().unwrap();
        assert_eq!(v["round"]["outcome"], "completed");
        assert_eq!(v["round"]["breakdown"]["sweep"], 1.25);
        assert!(total(&c) > 20 + 40);
        assert!(open_block(&c).unwrap().is_none());
    }

    #[test]
    fn starting_another_block_abandons_the_running_round() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start_round(&c, t, 25, &lineup(&["A-1"]), Some(7), None).unwrap();
        let b = start(&c, t + 10 * MIN, "focus", 25, None).unwrap();
        assert_eq!(b["superseded"]["round"]["outcome"], "abandoned");
        assert_eq!(rounds(&c, 5).unwrap()[0]["fight"], 7);
        // 20 base minutes (10 elapsed · 2) a fifth, at tier 1
        assert_eq!(total(&c), 4);
    }

    #[test]
    fn prep_is_banked_into_the_next_round_once() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        assert_eq!(prep(&c, t, 3.0, 2, 1, 0).unwrap()["pending"], 3 + 10 + 10);
        assert_eq!(total(&c), 23, "prep shows in the ledger straight away");
        start_round(&c, t, 10, &[], None, None).unwrap();
        let v = finish(&c, t + 10 * MIN, "completed").unwrap();
        assert_eq!(v["round"]["breakdown"]["prep"], 23);
        assert_eq!(v["xp"], 20 + 23, "prep is added after the multipliers");
        assert_eq!(total(&c), 43, "the round row holds the rest: nothing is counted twice");
        // spent: the next round starts from zero
        start_round(&c, t + 20 * MIN, 10, &[], None, None).unwrap();
        assert_eq!(finish(&c, t + 30 * MIN, "completed").unwrap()["round"]["breakdown"]["prep"], 0);
        assert_eq!(prep(&c, t, 0.0, 0, 0, 0).unwrap()["xp"], 0);
    }

    #[test]
    fn signals_are_validated_and_ignored_without_a_round() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        assert!(!signal(&c, t, "defeat", Some("A-1"), None).unwrap(), "no round: nothing recorded");
        start_round(&c, t, 10, &[], None, None).unwrap();
        assert!(signal(&c, t, "nope", Some("A-1"), None).is_err());
        assert!(signal(&c, t, "defeat", None, None).is_err(), "needs a boss");
        assert!(signal(&c, t, "prompt", Some("A-1"), None).is_err(), "needs the text");
        assert!(signal(&c, t, "read", None, Some("0")).is_err() && signal(&c, t, "read", None, Some("x")).is_err());
        assert!(signal(&c, t, "read", None, Some("12.5")).unwrap());
        assert!(signal(&c, t, "wait", Some("A-1"), None).unwrap());
    }

    #[test]
    fn the_live_meter_follows_the_signals() {
        let (_d, c) = temp_db();
        let t = local_ms(9, 0);
        start_round(&c, t, 25, &lineup(&["A-1"]), None, None).unwrap();
        signal(&c, t + 1000, "wait", Some("A-1"), None).unwrap();
        signal(&c, t + 11_000, "prompt", Some("A-1"), Some("ok")).unwrap();
        let r = active_round(&c, t + 11_000, true).unwrap().unwrap();
        let m = r["meter"].as_f64().unwrap();
        assert!(m > 0.6 && r["tier"] == 1.5, "{m}");
        let (f, round) = view(&c, t + 11_000, true).unwrap();
        assert_eq!(f["active"]["remaining_s"], 25 * 60 - 11);
        assert!(round["meter"].is_f64());
        let (f, round) = view(&c, t + 11_000, false).unwrap();
        assert!(f["active"]["remaining_s"].is_null() && round["meter"].is_null());
    }

    #[test]
    fn lineups_are_parsed_and_checked() {
        let l = parse_lineup(&json!(["A-1", {"key": "B-2", "solo": true, "objectives": true}])).unwrap();
        assert_eq!(l[1], Lineup { key: "B-2".into(), solo: true, objectives: true });
        assert!(parse_lineup(&json!("A-1")).is_err());
        assert!(parse_lineup(&json!(["A-1", "A-1"])).is_err());
        assert!(parse_lineup(&json!([""])).is_err());
        assert!(parse_lineup(&json!([5])).is_err());
    }
}
