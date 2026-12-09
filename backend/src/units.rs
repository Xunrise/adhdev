//! The ladder editor's units: one failing test each, in order per ticket, with what the last run recorded.
//! `files` and `steps` are stored as JSON text and come back as JSON.
use crate::db::rows;
use crate::tickets;
use crate::tools::{int_arg, str_arg};
use anyhow::{anyhow, bail, Result};
use rusqlite::{params_from_iter, types::Value as Sql, Connection};
use serde_json::{json, Value};

const STATUSES: [&str; 4] = ["todo", "red", "green", "stopped"];
const TEXT: [&str; 6] = ["title", "test_name", "test_code", "check_cmd", "card", "status"];
/// Nullable: a JSON null clears them.
const NULLABLE_TEXT: [&str; 7] = ["red_msg", "green_msg", "diff", "change", "started", "greened", "secs"];
const JSON_COLS: [&str; 2] = ["files", "steps"];
const INTS: [&str; 2] = ["tries", "help_level"];

fn shape(mut u: Value) -> Value {
    for k in JSON_COLS {
        let parsed = u[k].as_str().and_then(|s| serde_json::from_str(s).ok()).unwrap_or(json!([]));
        u[k] = parsed;
    }
    u
}

fn get(conn: &Connection, id: i64) -> Result<Value> {
    let r = rows(conn, "SELECT * FROM units WHERE id=?", [id])?;
    r.into_iter().next().map(shape).ok_or_else(|| crate::util::NotFound(format!("no unit {id}")).into())
}

pub fn list(conn: &Connection, ticket: &str) -> Result<Vec<Value>> {
    Ok(rows(conn, "SELECT * FROM units WHERE ticket=? ORDER BY idx, id", [ticket])?.into_iter().map(shape).collect())
}

pub fn add(conn: &Connection, a: &Value) -> Result<Value> {
    let ticket = tickets::get(conn, &str_arg(a, "ticket")?)?.key;
    let title = str_arg(a, "title")?;
    let idx: i64 =
        conn.query_row("SELECT COALESCE(MAX(idx), 0) + 1 FROM units WHERE ticket=?", [&ticket], |r| r.get(0))?;
    conn.execute("INSERT INTO units(ticket, idx, title) VALUES(?,?,?)", rusqlite::params![ticket, idx, title])?;
    let id = conn.last_insert_rowid();
    let mut rest = a.clone();
    rest["id"] = json!(id);
    rest.as_object_mut().map(|o| o.remove("title"));
    update(conn, &rest)
}

pub fn update(conn: &Connection, a: &Value) -> Result<Value> {
    let id = int_arg(a, "id")?;
    get(conn, id)?;
    let (mut sets, mut vals) = (vec![], vec![]);
    for (k, v) in a.as_object().into_iter().flatten() {
        let val = match k.as_str() {
            "id" | "ticket" => continue,
            c if TEXT.contains(&c) => Sql::Text(v.as_str().ok_or_else(|| anyhow!("{k} must be a string"))?.into()),
            "secs" => match v {
                Value::Null => Sql::Null,
                _ => Sql::Real(v.as_f64().ok_or_else(|| anyhow!("secs must be a number"))?),
            },
            c if NULLABLE_TEXT.contains(&c) => match v {
                Value::Null => Sql::Null,
                _ => Sql::Text(v.as_str().ok_or_else(|| anyhow!("{k} must be a string"))?.into()),
            },
            c if INTS.contains(&c) => Sql::Integer(v.as_i64().ok_or_else(|| anyhow!("{k} must be an integer"))?),
            c if JSON_COLS.contains(&c) => {
                if !v.is_array() {
                    bail!("{k} must be an array");
                }
                Sql::Text(v.to_string())
            }
            _ => bail!("unknown unit field {k}"),
        };
        if k == "status" && !STATUSES.contains(&val_str(&val)) {
            bail!("status must be one of {}", STATUSES.join(", "));
        }
        if k == "title" && val_str(&val).is_empty() {
            bail!("title required");
        }
        sets.push(format!("{k}=?"));
        vals.push(val);
    }
    if !sets.is_empty() {
        vals.push(Sql::Integer(id));
        conn.execute(&format!("UPDATE units SET {} WHERE id=?", sets.join(", ")), params_from_iter(vals))?;
    }
    get(conn, id)
}

fn val_str(v: &Sql) -> &str {
    match v {
        Sql::Text(s) => s,
        _ => "",
    }
}

pub fn delete(conn: &Connection, id: i64) -> Result<Value> {
    get(conn, id)?;
    conn.execute("DELETE FROM units WHERE id=?", [id])?;
    Ok(json!({"deleted": id}))
}

#[cfg(test)]
mod tests {
    use crate::db::tempdir::Dir;
    use crate::tmux::Tmux;
    use crate::tools::call;
    use crate::{ctx::Ctx, tickets};
    use serde_json::{json, Value};

    fn ctx() -> (Dir, Ctx, String) {
        let d = Dir::new();
        let c = Ctx::for_test(d.path(), Tmux::private("units-unit"));
        let conn = c.db().unwrap();
        conn.execute("INSERT INTO repos(name,path) VALUES('demo','/tmp')", []).unwrap();
        let key =
            tickets::create(&conn, tickets::NewTicket { repo: "demo".into(), title: "T".into(), ..Default::default() })
                .unwrap();
        (d, c, key)
    }

    fn t(c: &Ctx, name: &str, args: Value) -> Value {
        call(c, name, args).unwrap_or_else(|e| panic!("{name}: {e:#}"))
    }

    #[test]
    fn add_list_update_round_trip() {
        let (_d, c, k) = ctx();
        let u = t(
            &c,
            "unit.add",
            json!({"ticket": k, "title": "parses", "test_name": "parses_it", "files": ["src/lib.rs"]}),
        );
        assert_eq!(
            (u["idx"].as_i64(), u["status"].as_str(), u["test_name"].as_str()),
            (Some(1), Some("todo"), Some("parses_it"))
        );
        assert_eq!(u["files"], json!(["src/lib.rs"]));
        let id = u["id"].as_i64().unwrap();
        let u = t(
            &c,
            "unit.update",
            json!({"id": id, "status": "red", "tries": 2, "secs": 1.5, "red_msg": "boom", "steps": [{"t": "a"}]}),
        );
        assert_eq!((u["status"].as_str(), u["tries"].as_i64(), u["secs"].as_f64()), (Some("red"), Some(2), Some(1.5)));
        assert_eq!(u["steps"], json!([{"t": "a"}]));
        let u = t(&c, "unit.update", json!({"id": id, "red_msg": null}));
        assert!(u["red_msg"].is_null());
        let l = t(&c, "unit.list", json!({"ticket": k}));
        assert_eq!(l["units"].as_array().unwrap().len(), 1);
        assert_eq!(l["units"][0]["status"], "red");
    }

    #[test]
    fn missing_or_bad_arguments_error() {
        let (_d, c, k) = ctx();
        assert!(call(&c, "unit.add", json!({"title": "x"})).is_err());
        assert!(call(&c, "unit.add", json!({"ticket": k})).is_err());
        assert!(call(&c, "unit.add", json!({"ticket": "NOPE-1", "title": "x"})).is_err());
        assert!(call(&c, "unit.list", json!({})).is_err());
        assert!(call(&c, "unit.update", json!({"status": "red"})).is_err());
        assert!(call(&c, "unit.update", json!({"id": 99, "status": "red"})).is_err());
        assert!(call(&c, "unit.delete", json!({})).is_err());
        let id = t(&c, "unit.add", json!({"ticket": k, "title": "x"}))["id"].as_i64().unwrap();
        assert!(call(&c, "unit.update", json!({"id": id, "status": "won"})).is_err());
        assert!(call(&c, "unit.update", json!({"id": id, "bogus": 1})).is_err());
        assert!(call(&c, "unit.update", json!({"id": id, "files": "src"})).is_err());
    }

    #[test]
    fn idx_order_is_stable_after_a_delete() {
        let (_d, c, k) = ctx();
        let ids: Vec<i64> = ["a", "b", "c"]
            .iter()
            .map(|n| t(&c, "unit.add", json!({"ticket": k, "title": n}))["id"].as_i64().unwrap())
            .collect();
        t(&c, "unit.delete", json!({"id": ids[1]}));
        let d = t(&c, "unit.add", json!({"ticket": k, "title": "d"}));
        assert_eq!(d["idx"], 4);
        let titles: Vec<String> = t(&c, "unit.list", json!({"ticket": k}))["units"]
            .as_array()
            .unwrap()
            .iter()
            .map(|u| u["title"].as_str().unwrap().into())
            .collect();
        assert_eq!(titles, ["a", "c", "d"]);
    }
}
