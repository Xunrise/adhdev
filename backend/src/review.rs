//! The end-of-block review: what a focus block's window held, folded from the sessions' routes, their pinned notes
//! and the XP ledger. Counts only; nothing here scores.
use crate::route::{self, Route};
use crate::util::{iso_from_ms, ms_from_iso};
use crate::{notes, xp};
use anyhow::{bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

/// Window in ISO ms strings (same format as turn and event times, so they compare as text).
fn within(at: &str, (from, to): (&str, &str)) -> bool {
    at >= from && at <= to
}

fn shipped(status: &str) -> bool {
    let s = status.trim().to_lowercase();
    ["shipped", "ready", "done"].iter().any(|p| s.starts_with(p))
}

/// One session's slice of the window: legs that ended in it, with counts, and the titles of pinned notes whose
/// linked evidence node (`ev` on a line) falls in it. `None` when the session had nothing in the window.
pub fn session(key: &str, r: &Route, pinned: &[Value], win: (&str, &str)) -> Option<Value> {
    let mine = |n: &&route::Node| !n.inherited && within(&n.at, win);
    let legs: Vec<_> = r.nodes.iter().filter(mine).filter(|n| n.kind == "leg").collect();
    let ch = || legs.iter().flat_map(|l| &l.changes);
    let evidence: Vec<Value> = pinned
        .iter()
        .filter(|n| {
            n["lines"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|l| l["ev"].as_str())
                .any(|id| r.nodes.iter().any(|e| e.id == id && e.kind == "ev" && e.ev == Some("ok") && mine(&e)))
        })
        .map(|n| n["title"].clone())
        .collect();
    let found = r.nodes.iter().filter(mine).filter(|n| n.kind == "ev" && n.ev == Some("found")).count();
    if legs.is_empty() && found == 0 && evidence.is_empty() {
        return None;
    }
    Some(json!({
        "key": key,
        "legs": legs.iter().map(|l| json!({"id": l.id, "turn": l.turn, "headline": l.headline, "ended": l.ended}))
            .collect::<Vec<_>>(),
        "shipped": ch().filter(|c| shipped(&c.status)).count(),
        "unasked": ch().filter(|c| c.unasked).count(),
        "found": found,
        "evidence": evidence,
    }))
}

/// The digest of block `id` (the latest focus block when `None`). A block still running reviews up to `now`.
pub fn digest(conn: &Connection, id: Option<i64>, now: i64) -> Result<Value> {
    let row = |sql: &str, p: &[&dyn rusqlite::ToSql]| {
        conn.query_row(sql, p, |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, Option<String>>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, Option<String>>(3)?,
            ))
        })
        .optional()
    };
    let cols = "SELECT id, ref, started, ended FROM focus";
    let b = match id {
        Some(id) => row(&format!("{cols} WHERE id=?"), &[&id])?,
        None => row(&format!("{cols} WHERE kind='focus' ORDER BY id DESC LIMIT 1"), &[])?,
    };
    let Some((id, r#ref, started, ended)) = b else { bail!("no focus block") };
    let end = iso_from_ms(ended.as_deref().and_then(ms_from_iso).unwrap_or(now));
    let win = (started.as_str(), end.as_str());
    let mut st = conn.prepare("SELECT DISTINCT key FROM acp_turns WHERE ended >= ? AND started <= ? ORDER BY key")?;
    let keys = st.query_map(params![started, end], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let mut sessions = vec![];
    for k in keys {
        let pinned: Vec<Value> = notes::list(conn, &k)?.into_iter().filter(|n| n["pinned"] == true).collect();
        sessions.extend(session(&k, &route::for_key(conn, &k)?, &pinned, win));
    }
    let sum = |f: &str| sessions.iter().map(|s| s[f].as_u64().unwrap_or(0)).sum::<u64>();
    let titles: Vec<&Value> = sessions.iter().flat_map(|s| s["evidence"].as_array().into_iter().flatten()).collect();
    let (from_ms, to_ms) = (ms_from_iso(&started).unwrap_or(0), ms_from_iso(&end).unwrap_or(0));
    let xp: i64 = xp::log(conn, from_ms, to_ms + 1)?.iter().filter_map(|r| r["xp"].as_i64()).sum();
    Ok(json!({
        "block": id, "ref": r#ref, "started": started, "ended": end, "duration_s": (to_ms - from_ms) / 1000,
        "shipped": sum("shipped"), "unasked": sum("unasked"), "found": sum("found"), "evidence": titles, "xp": xp,
        "sessions": sessions,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;
    use crate::{focus, xp};

    const MIN: i64 = 60_000;
    // 2026-12-01T10:00:00Z
    const T0: i64 = 1_796_119_200_000;

    fn turn(c: &Connection, key: &str, at_min: i64, reply: &str) {
        c.execute(
            "INSERT INTO acp_turns(key,kind,started,ended,prompt,reply) VALUES(?,?,?,?,?,?)",
            params![key, "user", iso_from_ms(T0 + at_min * MIN), iso_from_ms(T0 + at_min * MIN + 30_000), "go", reply],
        )
        .unwrap();
    }

    #[test]
    fn the_digest_counts_what_the_window_held() {
        let (_d, c) = temp_db();
        turn(&c, "A-1", -20, "```changes\nheadline: Before\n- Old | shipped\n```"); // outside
        turn(
            &c,
            "A-1",
            5,
            "```changes\nheadline: Restarts\n- Restart | shipped\n- Pill | found by Claude\n- Rows | not asked for\nchecked: 41 green\n```",
        );
        turn(&c, "B-2", 10, "```changes\nheadline: Docs\n- Page | ready for review\n- Typo | in progress\n```");
        turn(&c, "A-1", 40, "```changes\nheadline: After\n- New | shipped\n```"); // outside
        let n = notes::add(&c, "A-1", "Restarts hold", &json!([{"text": "x", "mark": "ok", "ev": "c2-0"}])).unwrap();
        notes::pin(&c, n["id"].as_i64().unwrap(), true).unwrap();
        notes::add(&c, "A-1", "Unpinned", &json!([{"text": "x", "mark": "ok", "ev": "c2-0"}])).unwrap();
        let b = focus::start(&c, T0, "focus", 25, None).unwrap();
        focus::stop(&c, T0 + 25 * MIN, "completed").unwrap();
        xp::award_at(&c, &iso_from_ms(T0 - 10 * MIN), "item", "adhd:X", 10, "before").unwrap();
        let d = digest(&c, b["id"].as_i64(), T0 + 99 * MIN).unwrap();
        assert_eq!(d["duration_s"], 1500);
        assert_eq!((d["shipped"].as_u64(), d["unasked"].as_u64(), d["found"].as_u64()), (Some(2), Some(1), Some(1)));
        assert_eq!(d["evidence"], json!(["Restarts hold"]));
        assert_eq!(d["xp"], 25, "the block's own XP, not the earlier row");
        let s = d["sessions"].as_array().unwrap();
        assert_eq!(s.iter().map(|s| s["key"].as_str().unwrap()).collect::<Vec<_>>(), ["A-1", "B-2"]);
        assert_eq!(s[0]["legs"].as_array().unwrap().len(), 1);
        assert_eq!(s[0]["legs"][0]["headline"], "Restarts");
        assert_eq!(digest(&c, None, T0).unwrap()["block"], b["id"], "the latest block when omitted");
    }

    #[test]
    fn an_empty_block_is_all_zeros_and_no_block_is_an_error() {
        let (_d, c) = temp_db();
        assert!(digest(&c, None, T0).is_err());
        let b = focus::start(&c, T0, "focus", 1, None).unwrap();
        let d = digest(&c, b["id"].as_i64(), T0 + 30_000).unwrap(); // still running: up to now
        assert_eq!(d["duration_s"], 30);
        assert_eq!(
            (d["shipped"].as_u64(), d["unasked"].as_u64(), d["found"].as_u64(), d["xp"].as_i64()),
            (Some(0), Some(0), Some(0), Some(0))
        );
        assert_eq!((d["evidence"].as_array().unwrap().len(), d["sessions"].as_array().unwrap().len()), (0, 0));
    }
}
