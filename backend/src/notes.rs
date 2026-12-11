//! Notes: post-its holding what the user is after. Claude may suggest them (`note:` lines of a changes block);
//! nothing here counts or scores.
use crate::util::now_iso;
use anyhow::{bail, Result};
use rusqlite::{params, Connection};
use serde_json::{json, Value};

const COLS: &str = "id, key, title, lines, was, pinned, suggested, away, by, turn, x, y, created";

fn row(r: &rusqlite::Row) -> rusqlite::Result<Value> {
    let json = |i: usize| -> rusqlite::Result<Value> {
        Ok(serde_json::from_str(&r.get::<_, String>(i)?).unwrap_or(json!([])))
    };
    Ok(json!({
        "id": r.get::<_, i64>(0)?, "key": r.get::<_, String>(1)?, "title": r.get::<_, String>(2)?,
        "lines": json(3)?, "was": json(4)?,
        "pinned": r.get::<_, i64>(5)? != 0, "suggested": r.get::<_, i64>(6)? != 0, "away": r.get::<_, i64>(7)? != 0,
        "by": r.get::<_, String>(8)?, "turn": r.get::<_, Option<i64>>(9)?,
        "x": r.get::<_, Option<f64>>(10)?, "y": r.get::<_, Option<f64>>(11)?, "created": r.get::<_, String>(12)?,
    }))
}

pub fn get(c: &Connection, id: i64) -> Result<Value> {
    match c.query_row(&format!("SELECT {COLS} FROM notes WHERE id=?"), [id], row) {
        Ok(n) => Ok(n),
        Err(rusqlite::Error::QueryReturnedNoRows) => bail!("no note {id}"),
        Err(e) => Err(e.into()),
    }
}

/// A session's notes, oldest first; empty for an unknown key.
pub fn list(c: &Connection, key: &str) -> Result<Vec<Value>> {
    let mut s = c.prepare(&format!("SELECT {COLS} FROM notes WHERE key=? ORDER BY id"))?;
    let rows = s.query_map([key], row)?.collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

pub fn add(c: &Connection, key: &str, title: &str, lines: &Value) -> Result<Value> {
    let lines = if lines.is_array() { lines.clone() } else { json!([]) };
    c.execute(
        "INSERT INTO notes(key, title, lines, created) VALUES(?,?,?,?)",
        params![key, title.trim(), lines.to_string(), now_iso()],
    )?;
    get(c, c.last_insert_rowid())
}

/// Any of `title`, `lines`, `x`, `y`. A changed title keeps the old one in `was`, newest first; an empty one is refused.
pub fn update(c: &Connection, id: i64, a: &Value) -> Result<Value> {
    let old = get(c, id)?;
    if let Some(t) = a["title"].as_str() {
        let t = t.trim();
        if t.is_empty() {
            bail!("title must not be empty");
        }
        if t != old["title"].as_str().unwrap_or_default() {
            let mut was = vec![old["title"].clone()];
            was.extend(old["was"].as_array().cloned().unwrap_or_default());
            c.execute("UPDATE notes SET title=?, was=? WHERE id=?", params![t, json!(was).to_string(), id])?;
        }
    }
    if a["lines"].is_array() {
        c.execute("UPDATE notes SET lines=? WHERE id=?", params![a["lines"].to_string(), id])?;
    }
    for k in ["x", "y"] {
        if let Some(v) = a[k].as_f64() {
            c.execute(&format!("UPDATE notes SET {k}=? WHERE id=?"), params![v, id])?;
        }
    }
    get(c, id)
}

/// Pinning a suggestion accepts it: it stops being one but keeps its `by`.
pub fn pin(c: &Connection, id: i64, pinned: bool) -> Result<Value> {
    get(c, id)?;
    c.execute("UPDATE notes SET pinned=?, suggested=0 WHERE id=?", params![pinned, id])?;
    get(c, id)
}

pub fn away(c: &Connection, id: i64, away: bool) -> Result<Value> {
    get(c, id)?;
    c.execute("UPDATE notes SET away=? WHERE id=?", params![away, id])?;
    get(c, id)
}

/// Deletes a suggestion or a note that never got a title; anything else is the user's and stays.
pub fn dismiss(c: &Connection, id: i64) -> Result<Value> {
    let n = get(c, id)?;
    if n["suggested"] != json!(true) && n["title"] != json!("") {
        bail!("only a suggested or untitled note can be dismissed");
    }
    c.execute("DELETE FROM notes WHERE id=?", [id])?;
    Ok(n)
}

/// Claude's `note:` lines of a turn become suggested notes, skipping titles the key already has (any case).
pub fn suggest(c: &Connection, key: &str, turn: i64, titles: &[String]) -> Result<()> {
    for t in titles.iter().map(|t| t.trim()).filter(|t| !t.is_empty()) {
        c.execute(
            "INSERT INTO notes(key, title, suggested, by, turn, created)
             SELECT ?1, ?2, 1, 'claude', ?3, ?4 WHERE NOT EXISTS (SELECT 1 FROM notes WHERE key=?1 AND lower(title)=lower(?2))",
            params![key, t, turn, now_iso()],
        )?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rewording_keeps_old_titles_newest_first_and_an_empty_one_is_refused() {
        let (_d, c) = crate::db::temp_db();
        let n = add(&c, "A-1", "Fast", &json!([{"text": "x", "mark": null, "ev": null}])).unwrap();
        let id = n["id"].as_i64().unwrap();
        assert_eq!(n["by"], "you");
        update(&c, id, &json!({"title": "Faster"})).unwrap();
        update(&c, id, &json!({"title": "Faster"})).unwrap();
        let n = update(&c, id, &json!({"title": "Fastest", "x": 1.5})).unwrap();
        assert_eq!(
            (n["title"].as_str(), n["was"].clone(), n["x"].clone()),
            (Some("Fastest"), json!(["Faster", "Fast"]), json!(1.5))
        );
        assert!(update(&c, id, &json!({"title": "  "})).is_err());
        let n = update(&c, id, &json!({"lines": []})).unwrap();
        assert_eq!((n["title"].as_str(), n["lines"].clone()), (Some("Fastest"), json!([])));
    }

    #[test]
    fn only_suggestions_are_dismissed_and_pinning_one_accepts_it() {
        let (_d, c) = crate::db::temp_db();
        suggest(&c, "A-1", 7, &["Idea".into(), "Other".into()]).unwrap();
        let ids: Vec<i64> = list(&c, "A-1").unwrap().iter().map(|n| n["id"].as_i64().unwrap()).collect();
        dismiss(&c, ids[1]).unwrap();
        assert_eq!(list(&c, "A-1").unwrap().len(), 1);
        let n = pin(&c, ids[0], true).unwrap();
        assert_eq!(
            (n["suggested"].clone(), n["pinned"].clone(), n["by"].clone()),
            (json!(false), json!(true), json!("claude"))
        );
        assert!(dismiss(&c, ids[0]).is_err(), "pinned, no longer a suggestion");
        let mine = add(&c, "A-1", "Mine", &json!([])).unwrap();
        assert!(dismiss(&c, mine["id"].as_i64().unwrap()).is_err());
        let blank = add(&c, "A-1", "", &json!([])).unwrap();
        dismiss(&c, blank["id"].as_i64().unwrap()).unwrap();
        assert_eq!(away(&c, ids[0], true).unwrap()["away"], json!(true));
    }

    #[test]
    fn suggestions_skip_titles_the_key_has_and_carry_their_turn() {
        let (_d, c) = crate::db::temp_db();
        add(&c, "A-1", "Keep it fast", &json!([])).unwrap();
        suggest(&c, "A-1", 3, &["keep it FAST".into(), "New one".into(), "new one".into(), " ".into()]).unwrap();
        suggest(&c, "B-2", 4, &["New one".into()]).unwrap();
        let l = list(&c, "A-1").unwrap();
        assert_eq!(l.len(), 2);
        assert_eq!(
            (l[1]["title"].as_str(), l[1]["turn"].clone(), l[1]["by"].as_str(), l[1]["suggested"].clone()),
            (Some("New one"), json!(3), Some("claude"), json!(true))
        );
        assert_eq!(list(&c, "B-2").unwrap().len(), 1);
        assert!(list(&c, "NOPE").unwrap().is_empty());
    }
}
