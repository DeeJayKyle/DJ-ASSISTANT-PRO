//! Batch tag editor: change catalogue fields for many tracks at once, each
//! track getting its own value (fill-down, find and replace and so on are done
//! in the screen), and undo a whole batch exactly.
//!
//! Only the catalogue changes. The DJ's values go into `track_user`, which
//! overrides what the files' tags say; the files themselves are untouched
//! until the DJ writes tags to files with the separate, previewed step.
//! Every batch keeps each track's previous value, so undo puts back exactly
//! what was there, and skips any value that has been changed again since.
use crate::db::now_ms;
use crate::error::{invalid, Result};
use crate::library::COLORS;
use rusqlite::types::Value as Sql;
use rusqlite::{params, Connection, OptionalExtension};
use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Clone, Copy)]
enum Kind {
    Text(usize),
    Int(i64, i64),
    Bpm,
    Color,
    CleanExplicit,
}

/// (field the screen uses, track_user column, kind of value)
const FIELDS: &[(&str, &str, Kind)] = &[
    ("title", "title", Kind::Text(300)),
    ("artist", "artist", Kind::Text(300)),
    ("album", "album", Kind::Text(300)),
    ("genre", "genre", Kind::Text(120)),
    ("year", "year", Kind::Int(1000, 9999)),
    ("original_year", "original_year", Kind::Int(1000, 9999)),
    ("bpm", "bpm", Kind::Bpm),
    ("key", "musical_key", Kind::Text(12)),
    ("energy", "energy", Kind::Int(1, 10)),
    ("rating", "rating", Kind::Int(0, 5)),
    ("mood", "mood", Kind::Text(80)),
    ("color", "color", Kind::Color),
    ("version_label", "version_label", Kind::Text(80)),
    ("clean_explicit", "clean_explicit", Kind::CleanExplicit),
    ("record_label", "record_label", Kind::Text(200)),
    ("event", "event", Kind::Text(100)),
    ("notes", "notes", Kind::Text(4000)),
];

pub fn field_names() -> Vec<&'static str> {
    FIELDS.iter().map(|f| f.0).collect()
}

fn column(field: &str) -> Result<(&'static str, Kind)> {
    FIELDS
        .iter()
        .find(|f| f.0 == field)
        .map(|f| (f.1, f.2))
        .ok_or_else(|| crate::error::Error::Invalid(format!("“{field}” can't be batch edited")))
}

/// Turn what the screen sent into the stored value, with the same rules as
/// single-track editing. An empty value clears the DJ's value (the file's own
/// tag shows again).
fn normalise(field: &str, kind: Kind, v: &Value) -> Result<Sql> {
    let text = match v {
        Value::Null => return Ok(Sql::Null),
        Value::String(s) => s.trim().to_string(),
        Value::Number(n) => n.to_string(),
        _ => return invalid(format!("{field}: unsupported value")),
    };
    if text.is_empty() {
        return Ok(Sql::Null);
    }
    Ok(match kind {
        Kind::Text(max) => {
            if text.chars().count() > max {
                return invalid(format!("{field} is too long (max {max} characters)"));
            }
            Sql::Text(text)
        }
        Kind::Int(lo, hi) => match text.parse::<f64>() {
            Ok(n) if n.fract() == 0.0 && (lo as f64..=hi as f64).contains(&n) => {
                Sql::Integer(n as i64)
            }
            _ => return invalid(format!("{field} must be a whole number from {lo} to {hi}")),
        },
        Kind::Bpm => match text.parse::<f64>() {
            Ok(b) if b > 0.0 && b < 1000.0 => Sql::Real((b * 100.0).round() / 100.0),
            _ => return invalid("BPM must be between 0 and 1000"),
        },
        Kind::Color => {
            let c = text.to_lowercase();
            if !COLORS.contains(&c.as_str()) {
                return invalid(format!("unknown colour “{text}”"));
            }
            Sql::Text(c)
        }
        Kind::CleanExplicit => {
            let c = text.to_lowercase();
            if c != "clean" && c != "explicit" {
                return invalid("clean/explicit must be “clean” or “explicit”");
            }
            Sql::Text(c)
        }
    })
}

fn to_json(v: &Sql) -> Value {
    match v {
        Sql::Null => Value::Null,
        Sql::Integer(i) => json!(i),
        Sql::Real(f) => json!(f),
        Sql::Text(s) => json!(s),
        Sql::Blob(_) => Value::Null,
    }
}

fn from_json(v: &Value) -> Sql {
    match v {
        Value::Null => Sql::Null,
        Value::Number(n) if n.is_i64() => Sql::Integer(n.as_i64().unwrap_or(0)),
        Value::Number(n) => Sql::Real(n.as_f64().unwrap_or(0.0)),
        Value::String(s) => Sql::Text(s.clone()),
        other => Sql::Text(other.to_string()),
    }
}

fn same(a: &Sql, b: &Sql) -> bool {
    match (a, b) {
        (Sql::Integer(x), Sql::Real(y)) | (Sql::Real(y), Sql::Integer(x)) => {
            (*x as f64 - y).abs() < 1e-9
        }
        (Sql::Real(x), Sql::Real(y)) => (x - y).abs() < 1e-9,
        _ => a == b,
    }
}

fn current(conn: &Connection, col: &str, id: i64) -> Result<Sql> {
    Ok(conn
        .query_row(
            &format!("SELECT {col} FROM track_user WHERE track_id=?1"),
            params![id],
            |r| r.get::<_, Sql>(0),
        )
        .optional()?
        .unwrap_or(Sql::Null))
}

/// The editor grid: what each track currently shows for every field, and which
/// fields carry the DJ's own value (the rest come from the file or analysis).
pub fn rows(conn: &Connection, ids: &[i64]) -> Result<Vec<Value>> {
    if ids.len() > 5000 {
        return invalid("the tag editor takes up to 5000 tracks at a time");
    }
    let mut st = conn.prepare_cached(
        "SELECT t.id, t.file_name, t.presence,
            COALESCE(u.title,t.title), COALESCE(u.artist,t.artist), COALESCE(u.album,t.album), COALESCE(u.genre,t.genre),
            COALESCE(u.year,t.year), COALESCE(u.original_year,t.original_year), COALESCE(u.bpm,t.bpm_tag,a.bpm),
            COALESCE(u.musical_key,t.key_tag,a.camelot), COALESCE(u.energy,a.energy), u.rating, u.mood, u.color,
            u.version_label, u.clean_explicit, COALESCE(u.record_label,t.label), u.event, u.notes,
            u.title, u.artist, u.album, u.genre, u.year, u.original_year, u.bpm, u.musical_key, u.energy, u.rating,
            u.mood, u.color, u.version_label, u.clean_explicit, u.record_label, u.event, u.notes
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id LEFT JOIN analysis a ON a.track_id=t.id
         WHERE t.id=?1",
    )?;
    let mut out = vec![];
    for id in ids {
        let row = st
            .query_row(params![id], |r| {
                let mut values = serde_json::Map::new();
                let mut own = vec![];
                for (i, f) in FIELDS.iter().enumerate() {
                    let v: Sql = r.get(3 + i)?;
                    values.insert(f.0.to_string(), to_json(&v));
                    let o: Sql = r.get(3 + FIELDS.len() + i)?;
                    if o != Sql::Null {
                        own.push(f.0);
                    }
                }
                Ok(
                    json!({"id": r.get::<_, i64>(0)?, "file_name": r.get::<_, String>(1)?,
                    "present": r.get::<_, String>(2)? == "present", "values": values, "own": own}),
                )
            })
            .optional()?;
        if let Some(r) = row {
            out.push(r);
        }
    }
    Ok(out)
}

#[derive(Debug, Clone, Deserialize)]
pub struct Edit {
    pub id: i64,
    pub field: String,
    #[serde(default)]
    pub value: Value,
}

/// Save a batch. Everything is checked first, so one bad value saves nothing.
/// Edits that wouldn't change anything are left out.
pub fn apply(conn: &Connection, edits: &[Edit], label: Option<&str>) -> Result<Value> {
    if edits.is_empty() {
        return invalid("there are no changes to save");
    }
    if edits.len() > 100_000 {
        return invalid("too many changes in one batch (max 100000)");
    }
    let mut planned: Vec<(i64, &'static str, &str, Sql)> = vec![];
    for e in edits {
        let (col, kind) = column(&e.field)?;
        let v = normalise(&e.field, kind, &e.value)?;
        planned.push((
            e.id,
            col,
            FIELDS.iter().find(|f| f.0 == e.field).unwrap().0,
            v,
        ));
    }
    let tx = conn.unchecked_transaction()?;
    let now = now_ms();
    tx.execute(
        "INSERT INTO tag_batches(label, edits, created_at) VALUES (?1, 0, ?2)",
        params![label.map(|l| l.chars().take(120).collect::<String>()), now],
    )?;
    let batch = tx.last_insert_rowid();
    let mut changed = 0usize;
    let mut unchanged = 0usize;
    let mut missing = 0usize;
    for (id, col, field, new) in &planned {
        let exists: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM tracks WHERE id=?1)",
            params![id],
            |r| r.get(0),
        )?;
        if !exists {
            missing += 1;
            continue;
        }
        let old = current(&tx, col, *id)?;
        if same(&old, new) {
            unchanged += 1;
            continue;
        }
        tx.execute(
            "INSERT OR IGNORE INTO track_user(track_id, updated_at) VALUES (?1, ?2)",
            params![id, now],
        )?;
        tx.execute(
            &format!("UPDATE track_user SET {col}=?1, updated_at=?2 WHERE track_id=?3"),
            params![new, now, id],
        )?;
        tx.execute(
            "INSERT INTO tag_batch_edits(batch_id, track_id, field, old_value, new_value) VALUES (?1,?2,?3,?4,?5)",
            params![batch, id, field, to_json(&old).to_string(), to_json(new).to_string()],
        )?;
        changed += 1;
    }
    if changed == 0 {
        // Nothing to keep: no empty batch in the history.
        tx.rollback()?;
        return Ok(
            json!({"batch_id": null, "changed": 0, "unchanged": unchanged, "missing": missing}),
        );
    }
    tx.execute(
        "UPDATE tag_batches SET edits=?1 WHERE id=?2",
        params![changed as i64, batch],
    )?;
    tx.commit()?;
    Ok(json!({"batch_id": batch, "changed": changed, "unchanged": unchanged, "missing": missing}))
}

/// Put back what a batch replaced. A value that was changed again after the
/// batch is left as it is and counted, so later work is never lost.
pub fn undo(conn: &Connection, batch: i64) -> Result<Value> {
    let undone: Option<Option<i64>> = conn
        .query_row(
            "SELECT undone_at FROM tag_batches WHERE id=?1",
            params![batch],
            |r| r.get(0),
        )
        .optional()?;
    match undone {
        None => return Err(crate::error::Error::NotFound("tag batch".into())),
        Some(Some(_)) => return invalid("that batch was already undone"),
        Some(None) => {}
    }
    let edits: Vec<(i64, String, String, String)> = conn
        .prepare("SELECT track_id, field, old_value, new_value FROM tag_batch_edits WHERE batch_id=?1 ORDER BY rowid DESC")?
        .query_map(params![batch], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
        .collect::<std::result::Result<_, _>>()?;
    let tx = conn.unchecked_transaction()?;
    let now = now_ms();
    let (mut restored, mut kept, mut gone) = (0usize, 0usize, 0usize);
    for (id, field, old, new) in &edits {
        let (col, _) = column(field)?;
        let exists: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM tracks WHERE id=?1)",
            params![id],
            |r| r.get(0),
        )?;
        if !exists {
            gone += 1;
            continue;
        }
        let want_now = from_json(&serde_json::from_str(new).unwrap_or(Value::Null));
        if !same(&current(&tx, col, *id)?, &want_now) {
            kept += 1;
            continue;
        }
        let back = from_json(&serde_json::from_str(old).unwrap_or(Value::Null));
        tx.execute(
            "INSERT OR IGNORE INTO track_user(track_id, updated_at) VALUES (?1, ?2)",
            params![id, now],
        )?;
        tx.execute(
            &format!("UPDATE track_user SET {col}=?1, updated_at=?2 WHERE track_id=?3"),
            params![back, now, id],
        )?;
        restored += 1;
    }
    tx.execute(
        "UPDATE tag_batches SET undone_at=?1 WHERE id=?2",
        params![now, batch],
    )?;
    tx.commit()?;
    Ok(json!({"restored": restored, "kept_newer": kept, "tracks_gone": gone}))
}

pub fn history(conn: &Connection, limit: i64) -> Result<Vec<Value>> {
    let mut st = conn.prepare(
        "SELECT b.id, b.label, b.edits, b.created_at, b.undone_at, COUNT(DISTINCT e.track_id)
         FROM tag_batches b LEFT JOIN tag_batch_edits e ON e.batch_id=b.id
         GROUP BY b.id ORDER BY b.id DESC LIMIT ?1",
    )?;
    let v = st
        .query_map(params![limit], |r| {
            Ok(json!({"id": r.get::<_, i64>(0)?, "label": r.get::<_, Option<String>>(1)?, "edits": r.get::<_, i64>(2)?,
                "created_at": r.get::<_, i64>(3)?, "undone_at": r.get::<_, Option<i64>>(4)?, "tracks": r.get::<_, i64>(5)?}))
        })?
        .collect::<std::result::Result<_, _>>()?;
    Ok(v)
}

/// Read-only cue overview for a crate's tracks: Serato cue points, loops and
/// beatgrid lock as stored in each file's tags. Nothing is written.
pub fn cue_overview(conn: &Connection, ids: &[i64]) -> Result<Value> {
    if ids.len() > 2000 {
        return invalid("the cue overview reads up to 2000 tracks at a time");
    }
    let mut out = vec![];
    let (mut with_cues, mut without, mut unreadable) = (0, 0, 0);
    for id in ids {
        let row: Option<(String, Option<String>, Option<String>, String, String)> = conn
            .query_row(
                "SELECT t.path, COALESCE(u.artist,t.artist), COALESCE(u.title,t.title,t.file_name), t.presence, t.file_name
                 FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
                params![id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
            )
            .optional()?;
        let Some((path, artist, title, presence, file_name)) = row else {
            continue;
        };
        let p = std::path::Path::new(&path);
        if presence != "present" || !p.is_file() {
            unreadable += 1;
            out.push(json!({"id": id, "artist": artist, "title": title, "file_name": file_name, "readable": false}));
            continue;
        }
        let m = crate::serato_lib::read_markers(p);
        if m.cues.is_empty() {
            without += 1;
        } else {
            with_cues += 1;
        }
        out.push(json!({"id": id, "artist": artist, "title": title, "file_name": file_name, "readable": true,
            "cues": m.cues, "loops": m.loops, "bpm_locked": m.bpm_locked, "grid_bpm": m.grid_bpm,
            "has_grid": !m.beatgrid.is_empty()}));
    }
    Ok(
        json!({"tracks": out, "with_cues": with_cues, "without_cues": without, "unreadable": unreadable,
        "note": "Read from the Serato data stored in each file's tags. Nothing is changed. Cue editing is not offered until it has been tested with real Serato installs and players."}),
    )
}
