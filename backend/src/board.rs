//! The read model behind `GET /api/board`: accounts → projects → items, merging external items with adhd
//! tickets, plus stats and the XP activity log. "Today" and every day boundary are local time.
use crate::ctx::Ctx;
use crate::util::{iso_from_ms, local_day};
use crate::{focus, score, xp};
use anyhow::Result;
use chrono::{Days, NaiveDate};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::hash::{Hash, Hasher};

const DAY_MS: i64 = 86_400_000;
/// The longest `archive_days` a project can have: done items are loaded this far back and filtered per project.
const MAX_DONE_WINDOW_DAYS: i64 = 30;
/// How far back the activity log reaches.
const LOG_DAYS: i64 = 370;

pub fn get(ctx: &Ctx) -> Result<Value> {
    build(&ctx.db()?, ctx.now())
}

fn due_date(due: &Option<String>) -> Option<NaiveDate> {
    due.as_deref()?.get(..10)?.parse().ok()
}

struct Raw {
    r#ref: String,
    source: String,
    title: String,
    status: String,
    due: Option<String>,
    url: Option<String>,
    done_at: Option<String>,
    ticket: Option<String>,
    priority: Option<i64>,
    account: String,
    project: String,
    phase: Option<String>,
    ready: bool,
    confirmed: bool,
}

impl Raw {
    /// Open = still to do. Waiting items are not open for the overdue and this-week flags: they have their own list.
    fn json(&self, today: NaiveDate) -> Value {
        let open = matches!(self.status.as_str(), "todo" | "doing" | "backlog");
        let due = due_date(&self.due).filter(|_| open);
        json!({
            "ref": self.r#ref, "source": self.source, "title": self.title, "status": self.status,
            "due": self.due, "url": self.url, "done_at": self.done_at, "ticket": self.ticket, "priority": self.priority,
            "phase": self.phase, "ready": self.ready, "confirmed": self.confirmed,
            "overdue": due.is_some_and(|d| d < today),
            "due_this_week": due.is_some_and(|d| d >= today && d <= today + Days::new(6)),
        })
    }
}

fn load(conn: &Connection, cutoff: &str) -> Result<Vec<Raw>> {
    let mut out = vec![];
    // ADHDev tickets, except those that only mirror an external item (the item stands for them)
    let mut st = conn.prepare(
        "SELECT t.key, t.title, t.status, t.updated, t.priority, COALESCE(t.project, t.repo), p.account, t.due, t.phase, t.ready, t.confirmed
         FROM tickets t LEFT JOIN projects p ON p.name = t.project
         WHERE (t.status IN ('todo','doing','backlog') OR (t.status='done' AND t.updated > ?))
           AND t.key NOT IN (SELECT ticket FROM items WHERE ticket IS NOT NULL)",
    )?;
    let rows = st.query_map([cutoff], |r| {
        let (key, status, updated): (String, String, String) = (r.get(0)?, r.get(2)?, r.get(3)?);
        Ok(Raw {
            r#ref: format!("adhd:{key}"),
            source: "adhd".into(),
            title: r.get(1)?,
            due: r.get(7)?,
            url: None,
            done_at: (status == "done").then_some(updated),
            ticket: Some(key),
            priority: r.get(4)?,
            account: r.get::<_, Option<String>>(6)?.unwrap_or_else(|| "Internal".into()),
            project: r.get(5)?,
            status,
            phase: r.get(8)?,
            ready: r.get(9)?,
            confirmed: r.get(10)?,
        })
    })?;
    for r in rows {
        out.push(r?);
    }
    // external items; a mirrored one shows its ticket's progress
    let mut st = conn.prepare(
        "SELECT i.source, i.ext_id, i.title,
                CASE WHEN t.status IN ('done','canceled') THEN 'done' WHEN t.status='doing' THEN 'doing' ELSE i.status END,
                CASE WHEN i.due_local IS NULL THEN i.due ELSE NULLIF(i.due_local,'') END,
                i.url, COALESCE(i.done_at, CASE WHEN t.status='done' THEN t.updated END), i.ticket,
                i.account, i.project, t.phase, t.ready, t.confirmed
         FROM items i LEFT JOIN tickets t ON t.key = i.ticket",
    )?;
    let rows = st.query_map([], |r| {
        let (source, ext): (String, String) = (r.get(0)?, r.get(1)?);
        Ok(Raw {
            r#ref: format!("{source}:{ext}"),
            source,
            title: r.get(2)?,
            status: r.get(3)?,
            due: r.get(4)?,
            url: r.get(5)?,
            done_at: r.get(6)?,
            ticket: r.get(7)?,
            priority: None,
            account: r.get::<_, Option<String>>(8)?.unwrap_or_else(|| "Unassigned".into()),
            project: r.get::<_, Option<String>>(9)?.unwrap_or_else(|| "Misc".into()),
            phase: r.get(10)?,
            ready: r.get::<_, Option<bool>>(11)?.unwrap_or(false),
            confirmed: r.get::<_, Option<bool>>(12)?.unwrap_or(false),
        })
    })?;
    for r in rows {
        let r = r?;
        if r.status != "done" || r.done_at.as_deref().is_some_and(|d| d > cutoff) {
            out.push(r);
        }
    }
    Ok(out)
}

/// The board as of `now_ms`. Its `rev` is a digest of everything else in it, so it changes only with the data.
pub fn build(conn: &Connection, now_ms: i64) -> Result<Value> {
    let today = local_day(now_ms);
    let cutoff = iso_from_ms(now_ms - MAX_DONE_WINDOW_DAYS * DAY_MS);
    // account -> (settings row, project -> items); the settings are read once per build
    type Account = (Option<Value>, BTreeMap<String, Vec<Raw>>);
    let mut tree: BTreeMap<String, Account> = BTreeMap::new();
    for row in crate::db::rows(conn, "SELECT * FROM accounts", [])? {
        let name = row["name"].as_str().unwrap_or_default().to_string();
        tree.entry(name).or_default().0 = Some(row);
    }
    let mut project_rows: BTreeMap<(String, String), Value> = BTreeMap::new();
    for row in crate::db::rows(conn, "SELECT * FROM board_projects", [])? {
        let key = |k: &str| row[k].as_str().unwrap_or_default().to_string();
        project_rows.insert((key("account"), key("name")), row);
    }
    for raw in load(conn, &cutoff)? {
        tree.entry(raw.account.clone()).or_default().1.entry(raw.project.clone()).or_default().push(raw);
    }
    let mut names: Vec<_> = tree.keys().cloned().collect();
    names.sort_by_key(|n| (matches!(n.as_str(), "Internal" | "Unassigned"), n.clone()));
    let mut accounts = vec![];
    for name in names {
        let (row, projects) = tree.remove(&name).unwrap_or_default();
        let text = |k: &str| row.as_ref().and_then(|r| r[k].as_str()).map(String::from);
        let account_days = row.as_ref().and_then(|r| r["archive_days"].as_i64());
        let color = text("color").or_else(|| (name == "Internal").then(|| crate::projects::INTERNAL_COLOR.to_string()));
        let mut counts = [0i64; 4]; // open, overdue, waiting, done
        let mut out = vec![];
        for (project, mut items) in projects {
            let prow = project_rows.get(&(name.clone(), project.clone()));
            let days = prow.and_then(|r| r["archive_days"].as_i64()).or(account_days).unwrap_or(7);
            let done_cutoff = iso_from_ms(now_ms - days * DAY_MS);
            items.retain(|i| i.status != "done" || i.done_at.as_deref().is_some_and(|d| d > done_cutoff.as_str()));
            if items.is_empty() {
                continue;
            }
            let (mut open, mut done): (Vec<_>, Vec<_>) = items.drain(..).partition(|i| i.status != "done");
            open.sort_by_key(|i| {
                (i.due.clone().unwrap_or_else(|| "~".into()), i.priority.unwrap_or(3), i.title.clone())
            });
            done.sort_by(|a, b| b.done_at.cmp(&a.done_at));
            let items: Vec<Value> = open.iter().chain(&done).map(|i| i.json(today)).collect();
            for i in &items {
                counts[0] += matches!(i["status"].as_str(), Some("todo" | "doing" | "backlog")) as i64;
                counts[1] += i["overdue"].as_bool().unwrap_or(false) as i64;
                counts[2] += (i["status"] == "waiting") as i64;
                counts[3] += (i["status"] == "done") as i64;
            }
            out.push(json!({"name": project, "settings": crate::projects::project_settings(prow), "items": items}));
        }
        if row.is_none() && out.is_empty() {
            continue; // a synthetic account whose items all aged out
        }
        accounts.push(json!({
            "name": name, "display_name": text("display_name"), "color": color,
            "settings": crate::projects::account_settings(row.as_ref()), "projects": out,
            "counts": {"open": counts[0], "overdue": counts[1], "waiting": counts[2], "done": counts[3]},
        }));
    }

    let by_day = xp::by_day(conn)?;
    let active: BTreeSet<NaiveDate> = by_day.keys().copied().collect();
    let (level, xp_into, xp_next) = score::level(xp::total(conn)?);
    let day = by_day.get(&today);
    let stats = json!({
        "xp": xp::total(conn)?, "level": level, "xp_into": xp_into, "xp_next": xp_next,
        "streak": score::streak(&active, today), "best_streak": score::best_streak(&active),
        "xp_today": day.map_or(0, |d| d.xp), "done_today": day.map_or(0, |d| d.items), "focus_today": day.map_or(0, |d| d.focus),
    });
    let days: Vec<Value> = by_day
        .iter()
        .map(|(d, v)| json!({"day": d.to_string(), "xp": v.xp, "done": v.items, "focus": v.focus}))
        .collect();
    let log = xp::log(conn, now_ms - LOG_DAYS * DAY_MS, now_ms + DAY_MS)?;
    let mut board = json!({"today": today.to_string(), "accounts": accounts, "stats": stats, "days": days, "log": log});
    // the rev covers what changes with the data; the live values (remaining time, meter, tier) tick every second
    let (focus, round) = focus::view(conn, now_ms, false)?;
    (board["focus"], board["round"]) = (focus, round);
    let mut h = std::collections::hash_map::DefaultHasher::new();
    board.to_string().hash(&mut h);
    board["rev"] = format!("{:016x}", h.finish()).into();
    (board["focus"], board["round"]) = focus::view(conn, now_ms, true)?;
    Ok(board)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;
    use crate::{items, tickets};
    use chrono::{Local, TimeZone};

    /// Epoch ms of a local wall-clock time, so the tests hold in any time zone.
    fn local_ms(y: i32, mo: u32, d: u32, h: u32) -> i64 {
        Local.with_ymd_and_hms(y, mo, d, h, 0, 0).unwrap().timestamp_millis()
    }

    fn ext(c: &Connection, now: i64, v: Value) {
        items::ingest(c, now, "secretary", &[v]).unwrap();
    }

    fn find<'a>(b: &'a Value, account: &str, project: &str) -> &'a Vec<Value> {
        let a = b["accounts"]
            .as_array()
            .unwrap()
            .iter()
            .find(|a| a["name"] == account)
            .unwrap_or_else(|| panic!("{account}"));
        a["projects"].as_array().unwrap().iter().find(|p| p["name"] == project).unwrap()["items"].as_array().unwrap()
    }

    fn ticket(c: &Connection, title: &str, project: Option<&str>) -> String {
        tickets::create(
            c,
            tickets::NewTicket {
                repo: "r".into(),
                title: title.into(),
                project: project.map(Into::into),
                ..Default::default()
            },
        )
        .unwrap()
    }

    #[test]
    fn overdue_and_due_this_week_follow_the_local_today() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 23); // late evening: UTC may already be tomorrow
        for (id, due, status) in [
            ("past", "2026-12-01", "todo"),
            ("today", "2026-12-02", "doing"),
            ("in6", "2026-12-08", "todo"),
            ("in7", "2026-12-09", "todo"),
            ("waiting", "2026-12-01", "waiting"),
            ("none", "", "todo"),
        ] {
            ext(
                &c,
                now,
                json!({"ext_id": id, "title": id, "status": status, "due": due, "account": "PSA", "project": "X"}),
            );
        }
        let b = build(&c, now).unwrap();
        assert_eq!(b["today"], "2026-12-02");
        let flags: BTreeMap<String, (bool, bool)> = find(&b, "PSA", "X")
            .iter()
            .map(|i| {
                (
                    i["title"].as_str().unwrap().into(),
                    (i["overdue"].as_bool().unwrap(), i["due_this_week"].as_bool().unwrap()),
                )
            })
            .collect();
        assert_eq!(flags["past"], (true, false));
        assert_eq!(flags["today"], (false, true));
        assert_eq!(flags["in6"], (false, true));
        assert_eq!(flags["in7"], (false, false));
        assert_eq!(flags["waiting"], (false, false));
        assert_eq!(flags["none"], (false, false));
        let counts = &b["accounts"][0]["counts"];
        assert_eq!(
            (counts["open"].as_i64(), counts["overdue"].as_i64(), counts["waiting"].as_i64()),
            (Some(5), Some(1), Some(1))
        );
        // a day later the same item is overdue
        let b = build(&c, now + DAY_MS).unwrap();
        assert!(find(&b, "PSA", "X").iter().find(|i| i["title"] == "today").unwrap()["overdue"].as_bool().unwrap());
    }

    #[test]
    fn defaults_unassigned_internal_misc_and_account_order() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        ext(&c, now, json!({"ext_id":"a","title":"loose"}));
        ext(&c, now, json!({"ext_id":"b","title":"zed","account":"Zed","project":"P"}));
        ext(&c, now, json!({"ext_id":"c","title":"alpha","account":"Alpha","project":"P"}));
        ticket(&c, "mine", Some("ADHDev"));
        c.execute("INSERT INTO accounts(name,color) VALUES('Empty','#fff')", []).unwrap();
        let b = build(&c, now).unwrap();
        let names: Vec<&str> = b["accounts"].as_array().unwrap().iter().map(|a| a["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["Alpha", "Empty", "Zed", "Internal", "Unassigned"]);
        assert_eq!(find(&b, "Unassigned", "Misc")[0]["title"], "loose");
        assert_eq!(find(&b, "Internal", "ADHDev")[0]["ref"], "adhd:R-1");
        assert_eq!(b["accounts"][1]["color"], "#fff");
    }

    #[test]
    fn a_project_with_an_account_files_its_tickets_there() {
        let (_d, c) = temp_db();
        ticket(&c, "t", Some("Proj"));
        c.execute("UPDATE projects SET account='Allianz' WHERE name='Proj'", []).unwrap();
        let b = build(&c, local_ms(2026, 12, 2, 12)).unwrap();
        assert_eq!(find(&b, "Allianz", "Proj").len(), 1);
    }

    #[test]
    fn mirror_duplicates_are_hidden_and_the_item_shows_the_ticket_progress() {
        let (_d, c) = temp_db();
        let now = ms_now();
        tickets::ensure_project(&c, "P").unwrap();
        crate::projects::set_repo(&c, "P", "r").unwrap();
        ext(&c, now, json!({"ext_id":"n1","title":"mail","account":"PSA","project":"X"}));
        let k = items::mirror(&c, "secretary:n1", "P", None).unwrap();
        let b = build(&c, now).unwrap();
        assert!(b["accounts"].as_array().unwrap().iter().all(|a| a["name"] != "Internal"), "the ticket row is hidden");
        assert_eq!(find(&b, "PSA", "X")[0]["status"], "todo");
        tickets::update(&c, &k, json!({"status":"doing"}).as_object().unwrap(), None).unwrap();
        let b = build(&c, now).unwrap();
        assert_eq!(
            (find(&b, "PSA", "X")[0]["status"].as_str(), find(&b, "PSA", "X")[0]["ticket"].as_str()),
            (Some("doing"), Some(k.as_str()))
        );
        tickets::close(&c, &k, None, "").unwrap();
        let b = build(&c, now).unwrap();
        assert_eq!(find(&b, "PSA", "X")[0]["status"], "done");
        assert!(find(&b, "PSA", "X")[0]["done_at"].is_string(), "done_at comes from the ticket");
    }

    fn ms_now() -> i64 {
        crate::util::now_ms()
    }

    #[test]
    fn done_items_stay_for_seven_days() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 10, 12);
        ext(
            &c,
            now,
            json!({"ext_id":"old","title":"old","status":"done","done_at":"2026-12-02T12:00:00.000Z","project":"X","account":"A"}),
        );
        ext(
            &c,
            now,
            json!({"ext_id":"new","title":"new","status":"done","done_at":"2026-12-05T12:00:00.000Z","project":"X","account":"A"}),
        );
        ext(&c, now, json!({"ext_id":"open","title":"open","project":"X","account":"A"}));
        let b = build(&c, now).unwrap();
        let titles: Vec<&str> = find(&b, "A", "X").iter().map(|i| i["title"].as_str().unwrap()).collect();
        assert_eq!(titles, ["open", "new"], "open first, the stale done item is gone");
        // tickets obey the same window
        let k = ticket(&c, "closed", None);
        tickets::close(&c, &k, None, "").unwrap();
        c.execute("UPDATE tickets SET updated='2026-12-01T00:00:00.000Z'", []).unwrap();
        assert!(build(&c, now).unwrap()["accounts"].as_array().unwrap().iter().all(|a| a["name"] != "Internal"));
    }

    #[test]
    fn stats_come_from_the_ledger_with_local_days() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        let at = |days_ago: i64| iso_from_ms(now - days_ago * DAY_MS);
        for (n, d) in [(0, 0), (1, 1), (2, 1), (3, 2), (4, 5)] {
            xp::award_at(&c, &at(d), "item", &format!("x:{n}"), 10, &format!("t{n}")).unwrap();
        }
        xp::award_at(&c, &at(0), "focus", "focus:1", 25, "").unwrap();
        let s = &build(&c, now).unwrap()["stats"];
        assert_eq!(s["xp"], 75);
        assert_eq!((s["level"].as_i64(), s["xp_into"].as_i64(), s["xp_next"].as_i64()), (Some(1), Some(75), Some(100)));
        assert_eq!((s["streak"].as_i64(), s["best_streak"].as_i64()), (Some(3), Some(3)));
        assert_eq!(
            (s["done_today"].as_i64(), s["xp_today"].as_i64(), s["focus_today"].as_i64()),
            (Some(1), Some(35), Some(1))
        );
        // before today's first XP the streak lives on from yesterday
        assert_eq!(build(&c, now - DAY_MS).unwrap()["stats"]["done_today"], 2, "yesterday had two");
        let early = build(&c, now + DAY_MS).unwrap();
        assert_eq!((early["stats"]["streak"].as_i64(), early["stats"]["done_today"].as_i64()), (Some(3), Some(0)));
        assert_eq!(early["days"].as_array().unwrap().len(), 4);
        let log = early["log"].as_array().unwrap();
        assert_eq!(log.len(), 6);
        assert_eq!((log[0]["title"].as_str(), log[0]["ref"].as_str()), (Some("t4"), Some("x:4")));
    }

    #[test]
    fn rev_changes_only_when_the_data_does() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        ext(&c, now, json!({"ext_id":"a","title":"a","account":"A","project":"P"}));
        let rev = |t: i64| build(&c, t).unwrap()["rev"].as_str().unwrap().to_string();
        let r1 = rev(now);
        assert_eq!(rev(now + 5_000), r1, "time passing alone changes nothing");
        ext(&c, now, json!({"ext_id":"a","title":"a changed","account":"A","project":"P"}));
        let r2 = rev(now);
        assert_ne!(r2, r1);
        items::done(&c, now, "secretary:a").unwrap();
        assert_ne!(rev(now), r2);
        assert_eq!(r1.len(), 16);
    }

    #[test]
    fn the_board_shows_the_running_block_and_round_and_the_rev_ignores_their_live_values() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        let b = build(&c, now).unwrap();
        assert!(b["focus"]["active"].is_null() && b["focus"]["last"].is_null() && b["round"].is_null());
        focus::start_round(
            &c,
            now,
            25,
            &[focus::Lineup { key: "A-1".into(), solo: false, objectives: false }],
            None,
            None,
        )
        .unwrap();
        let b1 = build(&c, now + 5_000).unwrap();
        let b2 = build(&c, now + 65_000).unwrap();
        assert_eq!(b1["rev"], b2["rev"], "only live values moved");
        assert_eq!(
            (b1["focus"]["active"]["remaining_s"].as_i64(), b2["focus"]["active"]["remaining_s"].as_i64()),
            (Some(1495), Some(1435))
        );
        assert_eq!((b1["round"]["lineup"][0]["key"].as_str(), b1["round"]["tier"].as_f64()), (Some("A-1"), Some(1.0)));
        assert!(b1["round"]["meter"].as_f64().unwrap() > b2["round"]["meter"].as_f64().unwrap());
        let r0 = build(&c, now).unwrap()["rev"].clone();
        focus::finish(&c, now + 5_000, "abandoned").unwrap();
        assert_ne!(build(&c, now + 5_000).unwrap()["rev"], r0, "an ended round changes the data");
    }

    #[test]
    fn finished_focus_and_rounds_reach_the_stats_and_the_log() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        focus::start(&c, now - 3_600_000, "focus", 25, None).unwrap();
        focus::stop(&c, now - 3_000_000, "completed").unwrap();
        focus::start_round(&c, now - 2_000_000, 25, &[], None, None).unwrap();
        focus::finish(&c, now - 1_000_000, "completed").unwrap();
        let b = build(&c, now).unwrap();
        assert_eq!(b["stats"]["focus_today"], 2);
        let kinds: Vec<_> = b["log"].as_array().unwrap().iter().map(|l| l["kind"].as_str().unwrap()).collect();
        assert_eq!(kinds, ["focus", "round"]);
        assert_eq!(b["focus"]["last"]["break_min"], 5);
        assert!(b["focus"]["active"].is_null());
    }

    fn obj(v: Value) -> serde_json::Map<String, Value> {
        v.as_object().unwrap().clone()
    }

    #[test]
    fn accounts_and_projects_carry_display_names_and_settings() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        ext(&c, now, json!({"ext_id": "a", "title": "a", "account": "PSA", "project": "X"}));
        ext(&c, now, json!({"ext_id": "b", "title": "b", "account": "PSA", "project": "Y"}));
        crate::projects::update_account(&c, "PSA", &obj(json!({"display_name": "Pesa", "due_edits": "override"})))
            .unwrap();
        crate::projects::update_board_project(
            &c,
            "PSA",
            "X",
            &obj(json!({"description": "d", "archive_days": 30})),
            None,
        )
        .unwrap();
        let b = build(&c, now).unwrap();
        let a = &b["accounts"][0];
        assert_eq!(a["display_name"], "Pesa");
        assert_eq!((&a["settings"]["due_edits"], &a["settings"]["kind"]), (&json!("override"), &Value::Null));
        assert!(a["settings"].get("color").is_none() && a["settings"].get("display_name").is_none());
        let (x, y) = (&a["projects"][0], &a["projects"][1]);
        assert_eq!((&x["settings"]["description"], &x["settings"]["archive_days"]), (&json!("d"), &json!(30)));
        assert_eq!(y["settings"]["archive_days"], Value::Null, "no row: everything inherits");
        assert!(y["settings"].as_object().unwrap().contains_key("import_target"));
        ticket(&c, "t", None);
        let b = build(&c, now).unwrap();
        let i = b["accounts"].as_array().unwrap().iter().find(|a| a["name"] == "Internal").unwrap();
        assert_eq!((&i["display_name"], i["settings"]["due_edits"].clone()), (&Value::Null, Value::Null));
    }

    #[test]
    fn the_due_shown_is_the_local_override_else_the_ingested_date() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        for id in ["plain", "moved", "cleared"] {
            ext(&c, now, json!({"ext_id": id, "title": id, "due": "2026-12-01", "account": "PSA", "project": "X"}));
        }
        c.execute("UPDATE items SET due_local='2026-12-20' WHERE ext_id='moved'", []).unwrap();
        c.execute("UPDATE items SET due_local='' WHERE ext_id='cleared'", []).unwrap();
        let t = ticket(&c, "mine", None);
        c.execute("UPDATE tickets SET due='2026-12-03' WHERE key=?", [&t]).unwrap();
        let b = build(&c, now).unwrap();
        let due = |title: &str, items: &Vec<Value>| items.iter().find(|i| i["title"] == title).unwrap().clone();
        let x = find(&b, "PSA", "X");
        assert_eq!(due("plain", x)["due"], "2026-12-01");
        assert_eq!(due("plain", x)["overdue"], true);
        let moved = due("moved", x);
        assert_eq!((&moved["due"], &moved["overdue"]), (&json!("2026-12-20"), &json!(false)));
        assert_eq!(due("cleared", x)["due"], Value::Null);
        let mine = due("mine", find(&b, "Internal", "r"));
        assert_eq!((&mine["due"], &mine["due_this_week"]), (&json!("2026-12-03"), &json!(true)));
    }

    #[test]
    fn done_items_stay_for_the_projects_archive_window() {
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 20, 12);
        for (id, project, days_ago) in
            [("a3", "X", 3), ("a10", "X", 10), ("a40", "X", 40), ("b10", "Y", 10), ("b3", "Y", 3)]
        {
            let done_at = iso_from_ms(now - days_ago * DAY_MS);
            ext(
                &c,
                now,
                json!({"ext_id": id, "title": id, "status": "done", "done_at": done_at, "account": "PSA", "project": project}),
            );
        }
        let titles = |b: &Value, p: &str| -> Vec<String> {
            let ps = b["accounts"][0]["projects"].as_array().unwrap();
            let items = ps.iter().find(|x| x["name"] == p).map_or(vec![], |x| x["items"].as_array().unwrap().clone());
            items.iter().map(|i| i["title"].as_str().unwrap().to_string()).collect()
        };
        let b = build(&c, now).unwrap();
        assert_eq!((titles(&b, "X"), titles(&b, "Y")), (vec!["a3".into()], vec!["b3".into()]), "default 7 days");
        crate::projects::update_account(&c, "PSA", &obj(json!({"archive_days": 1}))).unwrap();
        crate::projects::update_board_project(&c, "PSA", "X", &obj(json!({"archive_days": 30})), None).unwrap();
        let b = build(&c, now).unwrap();
        assert_eq!(titles(&b, "X"), ["a3", "a10"], "own window, 40 days is beyond every window");
        assert!(titles(&b, "Y").is_empty(), "inherits the account's one day");
        assert_eq!(b["accounts"][0]["counts"]["done"], 2);
    }

    #[test]
    fn writes_a_sample_when_asked() {
        let Ok(path) = std::env::var("BOARD_SAMPLE_OUT") else { return };
        let (_d, c) = temp_db();
        let now = local_ms(2026, 12, 2, 12);
        tickets::ensure_project(&c, "ADHDev").unwrap();
        crate::projects::set_repo(&c, "ADHDev", "ticket-cockpit").unwrap();
        c.execute("UPDATE projects SET account='SQUER' WHERE name='ADHDev'", []).unwrap();
        c.execute("INSERT OR REPLACE INTO accounts(name,color) VALUES('PSA','#2f80ed')", []).unwrap();
        let set = |v: Value| v.as_object().unwrap().clone();
        crate::projects::update_account(
            &c,
            "PSA",
            &set(json!({"display_name": "PSA Consulting", "kind": "client", "due_edits": "override"})),
        )
        .unwrap();
        crate::projects::update_board_project(
            &c,
            "PSA",
            "Offer",
            &set(json!({"description": "The offer for the client", "archive_days": 30})),
            None,
        )
        .unwrap();
        let a = ticket(&c, "Plan the dashboard", Some("ADHDev"));
        ticket(&c, "Write the app", Some("ADHDev"));
        ticket(&c, "Loose end", None);
        for (id, title, status, due, project) in [
            ("n1", "Send offer", "todo", "2026-12-01", "Offer"),
            ("n2", "Prepare workshop", "doing", "2026-12-04", "Offer"),
            ("n3", "Wait for contract", "waiting", "", "Offer"),
            ("n4", "Invoice", "done", "", "Billing"),
        ] {
            let mut v = json!({"ext_id": id, "title": title, "status": status, "account": "PSA", "project": project, "url": format!("https://notion.so/{id}")});
            if !due.is_empty() {
                v["due"] = due.into();
            }
            if status == "done" {
                v["done_at"] = iso_from_ms(now - 3_600_000).into();
            }
            ext(&c, now, v);
        }
        ext(&c, now, json!({"ext_id":"n5","title":"No client yet"}));
        items::mirror(&c, "secretary:n2", "ADHDev", None).unwrap();
        xp::award_at(&c, &iso_from_ms(now - DAY_MS), "item", "adhd:OLD-1", 10, "Yesterday's task").unwrap();
        tickets::close(&c, &a, None, "").unwrap();
        // close stamps the wall clock; pin it so the sample does not depend on the day it is written
        let at = iso_from_ms(now + 60_000);
        c.execute("UPDATE xp SET at=? WHERE ref=?", rusqlite::params![at, format!("adhd:{a}")]).unwrap();
        c.execute("UPDATE tickets SET updated=? WHERE key=?", rusqlite::params![at, a]).unwrap();
        focus::start(&c, now - 7_200_000, "focus", 25, Some("adhd:CLO-1")).unwrap();
        focus::stop(&c, now - 5_700_000, "completed").unwrap();
        focus::start_round(
            &c,
            now - 600_000,
            25,
            &[focus::Lineup { key: "COC-1".into(), solo: false, objectives: true }],
            None,
            Some("adhd:COC-1"),
        )
        .unwrap();
        focus::signal(&c, now - 300_000, "tool", Some("COC-1"), None).unwrap();
        let b = build(&c, now).unwrap();
        std::fs::write(path, serde_json::to_string_pretty(&b).unwrap()).unwrap();
    }
}
