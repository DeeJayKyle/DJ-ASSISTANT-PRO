//! Write-through, as in 2.x (`file_sync.dart`, `serato_sync.dart`): with
//! "Write changes into the music files" on (the default), every change to a
//! track's title, artist, album, genre, year, BPM, key, label or energy and
//! mood (as Grouping, "E7 · Uplifting") is also written into the file's tags
//! through the safe writer, and then into Serato's library so Serato shows
//! it without a rescan.
//!
//! Changes go into an outbox ([`enqueue`]) and a background writer
//! ([`flush`]) applies them one file at a time.
use crate::db::{self, now_ms};
use crate::error::Result;
use crate::serato_crates::{Backups, SeratoLib};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

/// Catalogue field → file tag field.
pub const SYNC_FIELDS: &[(&str, &str)] = &[
    ("title", "title"),
    ("artist", "artist"),
    ("album", "album"),
    ("genre", "genre"),
    ("year", "year"),
    ("bpm", "bpm"),
    ("key", "key"),
    ("record_label", "label"),
    ("grouping", "grouping"),
];

fn column(field: &str) -> Option<&'static str> {
    Some(match field {
        "title" => "title",
        "artist" => "artist",
        "album" => "album",
        "genre" => "genre",
        "year" => "year",
        "bpm" => "bpm",
        "key" => "musical_key",
        "record_label" => "record_label",
        _ => return None,
    })
}

fn tag_field(field: &str) -> Option<&'static str> {
    SYNC_FIELDS.iter().find(|(f, _)| *f == field).map(|(_, t)| *t)
}

pub fn on(conn: &Connection) -> Result<bool> {
    Ok(db::get_setting(conn, "sync_to_files")?.map(|v| v == "1").unwrap_or(true))
}

fn ensure(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS file_sync_queue (track_id INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE, \
         field TEXT NOT NULL, queued_at INTEGER NOT NULL, PRIMARY KEY (track_id, field)); \
         CREATE TABLE IF NOT EXISTS serato_sync_queue (track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE, \
         queued_at INTEGER NOT NULL);",
    )?;
    Ok(())
}

/// "E7 · Uplifting": energy (the DJ's, else analysed) and mood.
pub fn grouping_text(conn: &Connection, id: i64) -> Result<Option<String>> {
    let r: Option<(Option<f64>, Option<String>)> = conn
        .query_row(
            "SELECT COALESCE(u.energy, a.energy), u.mood FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id \
             LEFT JOIN analysis a ON a.track_id=t.id WHERE t.id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let Some((e, m)) = r else { return Ok(None) };
    let mut parts = vec![];
    if let Some(e) = e {
        parts.push(format!("E{}", e.round() as i64));
    }
    if let Some(m) = m.map(|m| m.trim().to_string()).filter(|m| !m.is_empty()) {
        parts.push(m);
    }
    Ok((!parts.is_empty()).then(|| parts.join(" · ")))
}

pub fn grouping_to_comment(conn: &Connection) -> Result<bool> {
    Ok(db::get_setting(conn, "energy_to_comment")?.as_deref() == Some("1"))
}

/// Queues `fields` of `ids` for writing (only when write-through is on).
pub fn enqueue(conn: &Connection, ids: &[i64], fields: &[&str]) -> Result<usize> {
    if !on(conn)? || ids.is_empty() {
        return Ok(0);
    }
    let mut fs: Vec<&str> = fields.iter().copied().filter(|f| tag_field(f).is_some()).collect();
    if fields.iter().any(|f| *f == "energy" || *f == "mood") && !fs.contains(&"grouping") {
        fs.push("grouping");
    }
    if fs.is_empty() {
        return Ok(0);
    }
    ensure(conn)?;
    let now = now_ms();
    let mut st = conn.prepare_cached("INSERT OR REPLACE INTO file_sync_queue (track_id, field, queued_at) VALUES (?1,?2,?3)")?;
    let mut n = 0;
    for id in ids {
        for f in &fs {
            n += st.execute(params![id, f, now])?;
        }
    }
    Ok(n)
}

/// Tracks waiting to be written.
pub fn queued(conn: &Connection) -> Result<i64> {
    ensure(conn)?;
    Ok(conn.query_row("SELECT COUNT(DISTINCT track_id) FROM file_sync_queue", [], |r| r.get(0))?)
}

pub fn serato_queued(conn: &Connection) -> Result<i64> {
    ensure(conn)?;
    Ok(conn.query_row("SELECT COUNT(*) FROM serato_sync_queue", [], |r| r.get(0))?)
}

/// Queues every track whose catalogue already holds a value of its own.
pub fn enqueue_all_edited(conn: &Connection) -> Result<usize> {
    if !on(conn)? {
        return Ok(0);
    }
    ensure(conn)?;
    let mut n = 0;
    for (f, _) in SYNC_FIELDS {
        if let Some(col) = column(f) {
            n += conn.execute(
                &format!("INSERT OR IGNORE INTO file_sync_queue (track_id, field, queued_at) SELECT track_id, ?1, ?2 FROM track_user WHERE {col} IS NOT NULL"),
                params![f, now_ms()],
            )?;
        }
    }
    Ok(n)
}

/// 2.x's number format: whole numbers without ".0".
pub fn num_text(v: f64) -> String {
    if (v - v.round()).abs() < 1e-9 {
        format!("{}", v.round() as i64)
    } else {
        let s = format!("{v:.2}");
        s.trim_end_matches('0').trim_end_matches('.').to_string()
    }
}

fn file_value(conn: &Connection, field: &str, v: &rusqlite::types::Value) -> Result<Option<String>> {
    use rusqlite::types::Value as V;
    let text = match v {
        V::Null => return Ok(None),
        V::Integer(i) => i.to_string(),
        V::Real(f) => num_text(*f),
        V::Text(s) => s.clone(),
        V::Blob(_) => return Ok(None),
    };
    Ok(Some(match field {
        "bpm" => {
            let b: f64 = text.parse().unwrap_or(0.0);
            let r = (b * 10.0).round() / 10.0;
            num_text(if (r - r.round()).abs() < 0.05 { r.round() } else { r })
        }
        "key" => {
            let cam = crate::analysis::normalize_key(&text).unwrap_or(text.clone());
            if db::get_setting(conn, "key_notation")?.as_deref() == Some("musical") {
                crate::analysis::musical_name(&cam).map(str::to_string).unwrap_or(cam)
            } else {
                cam
            }
        }
        _ => text,
    }))
}

/// What the file's `field` said before DJ Assistant first wrote it.
fn original_file_value(conn: &Connection, id: i64, field: &str) -> Result<Option<Option<String>>> {
    let mut st = conn.prepare_cached("SELECT changes_json FROM change_log WHERE track_id=?1 AND action='tag_write' AND status='done' ORDER BY id")?;
    let rows: Vec<String> = st.query_map([id], |r| r.get(0))?.collect::<std::result::Result<_, _>>()?;
    for r in rows {
        if let Ok(Value::Object(m)) = serde_json::from_str::<Value>(&r) {
            if let Some(Value::Array(a)) = m.get(field) {
                if let Some(first) = a.first() {
                    return Ok(Some(first.as_str().map(str::to_string)));
                }
            }
        }
    }
    Ok(None)
}

/// Writes queued changes into the files. Returns (written, skipped, failed)
/// and keeps it as `file_sync_last` for Settings.
pub fn flush(conn: &Connection, data_dir: &Path, ctl: Option<&crate::scanner::ScanControl>, progress: Option<&crate::jobs::Progress>) -> Result<(usize, usize, usize)> {
    ensure(conn)?;
    let ids: Vec<i64> = conn.prepare("SELECT DISTINCT track_id FROM file_sync_queue ORDER BY track_id")?.query_map([], |r| r.get(0))?.collect::<std::result::Result<_, _>>()?;
    if let Some(p) = progress {
        crate::jobs::set_total(p, ids.len() as u64);
    }
    let (mut written, mut skipped, mut failed) = (0, 0, 0);
    let mut errors: Vec<String> = vec![];
    for id in ids {
        if let Some(c) = ctl {
            if crate::jobs::wait_or_cancelled(c) {
                break;
            }
        }
        if !on(conn)? {
            break; // switched off while working
        }
        let fields: Vec<String> = conn.prepare_cached("SELECT field FROM file_sync_queue WHERE track_id=?1")?.query_map([id], |r| r.get(0))?.collect::<std::result::Result<_, _>>()?;
        let mut values: BTreeMap<String, Option<String>> = BTreeMap::new();
        for f in &fields {
            if f == "grouping" {
                if let Some(g) = grouping_text(conn, id)? {
                    values.insert("grouping".into(), Some(g.clone()));
                    if grouping_to_comment(conn)? {
                        values.insert("comment".into(), Some(g));
                    }
                }
                continue;
            }
            let (Some(col), Some(tf)) = (column(f), tag_field(f)) else { continue };
            let v: rusqlite::types::Value = conn
                .query_row(&format!("SELECT {col} FROM track_user WHERE track_id=?1"), [id], |r| r.get(0))
                .optional()?
                .unwrap_or(rusqlite::types::Value::Null);
            match file_value(conn, f, &v)? {
                Some(v) => {
                    values.insert(tf.into(), Some(v));
                }
                None => {
                    // cleared or undone after write-through changed the file:
                    // put back what the file said before
                    if let Some(old) = original_file_value(conn, id, tf)? {
                        values.insert(tf.into(), old);
                    }
                }
            }
        }
        let mut ok = true;
        if values.is_empty() {
            skipped += 1;
        } else {
            match crate::safe_write::preview(conn, &[id], &values).and_then(|plan| crate::safe_write::apply(conn, data_dir, &plan)) {
                Ok(res) => match res.first().and_then(|r| r.get("status")).and_then(|s| s.as_str()) {
                    Some("done") => {
                        written += 1;
                        conn.execute("INSERT OR REPLACE INTO serato_sync_queue (track_id, queued_at) VALUES (?1,?2)", params![id, now_ms()])?;
                    }
                    Some("failed") => {
                        failed += 1;
                        ok = false;
                        errors.push(res[0].get("message").and_then(|m| m.as_str()).unwrap_or("").to_string());
                    }
                    _ => skipped += 1,
                },
                Err(e) => {
                    failed += 1;
                    ok = false;
                    errors.push(e.to_string());
                }
            }
        }
        conn.execute("DELETE FROM file_sync_queue WHERE track_id=?1", [id])?;
        if let Some(p) = progress {
            crate::jobs::tick(p, ok);
        }
    }
    errors.truncate(5);
    db::set_setting(
        conn,
        "file_sync_last",
        &json!({"at": now_ms(), "written": written, "skipped": skipped, "failed": failed, "errors": errors}).to_string(),
    )?;
    Ok((written, skipped, failed))
}

/// What Serato's library should say for a track (fields as in
/// `serato_crates::DB_FIELDS`).
pub fn serato_values_for(conn: &Connection, id: i64) -> Result<BTreeMap<String, String>> {
    let r: Option<(Option<String>, Option<i64>, Option<String>, Option<String>, Option<f64>, Option<String>)> = conn
        .query_row(
            "SELECT COALESCE(u.genre, t.genre), COALESCE(u.year, t.year), COALESCE(u.album, t.album), \
             COALESCE(u.record_label, t.label), u.bpm, u.musical_key FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)),
        )
        .optional()?;
    let mut m = BTreeMap::new();
    let Some((genre, year, album, label, bpm, key)) = r else { return Ok(m) };
    let ne = |s: Option<String>| s.filter(|s| !s.is_empty());
    if let Some(v) = ne(genre) {
        m.insert("genre".into(), v);
    }
    if let Some(v) = year {
        m.insert("year".into(), v.to_string());
    }
    if let Some(v) = ne(album) {
        m.insert("album".into(), v);
    }
    if let Some(v) = ne(label) {
        m.insert("label".into(), v);
    }
    if let Some(g) = grouping_text(conn, id)? {
        if grouping_to_comment(conn)? {
            m.insert("comment".into(), g.clone());
        }
        m.insert("grouping".into(), g);
    }
    if let Some(b) = bpm {
        m.insert("bpm".into(), num_text(b));
    }
    if let Some(cam) = key.and_then(|k| crate::analysis::normalize_key(&k)) {
        m.insert("key".into(), crate::analysis::musical_name(&cam).map(str::to_string).unwrap_or(cam));
    }
    Ok(m)
}

/// Writes the queued tracks into every `_Serato_` folder's library. BPM and
/// key only where Serato has none of its own. Returns (tracks, fields, note
/// when Serato is open: the queue then stays for next time).
pub fn flush_serato(conn: &Connection, serato_dirs: &[PathBuf], backups_dir: &Path) -> Result<(usize, usize, Option<String>)> {
    ensure(conn)?;
    let ids: Vec<i64> = conn.prepare("SELECT track_id FROM serato_sync_queue")?.query_map([], |r| r.get(0))?.collect::<std::result::Result<_, _>>()?;
    if ids.is_empty() || serato_dirs.is_empty() {
        return Ok((0, 0, None));
    }
    let mut changes: HashMap<String, BTreeMap<String, String>> = HashMap::new();
    for id in ids {
        let path: Option<String> = conn.query_row("SELECT path FROM tracks WHERE id=?1", [id], |r| r.get(0)).optional()?;
        let Some(path) = path else { continue };
        let v = serato_values_for(conn, id)?;
        if !v.is_empty() {
            changes.insert(path, v);
        }
    }
    let (mut tracks, mut fields) = (0, 0);
    for d in serato_dirs {
        let lib = SeratoLib::new(d, Some(Backups::new(backups_dir.to_path_buf())));
        let known = lib.database_values();
        let mine: HashMap<String, BTreeMap<String, String>> = changes
            .iter()
            .map(|(p, v)| {
                let k = crate::paths::path_key(Path::new(p)).unwrap_or_default();
                let kv = known.get(&k);
                let m = v
                    .iter()
                    .filter(|(f, _)| !(*f == "bpm" && kv.map(|x| x.0.is_some()).unwrap_or(false)))
                    .filter(|(f, _)| !(*f == "key" && kv.map(|x| x.1.is_some()).unwrap_or(false)))
                    .map(|(f, v)| (f.clone(), v.clone()))
                    .collect();
                (p.clone(), m)
            })
            .collect();
        match lib.update_database(&mine) {
            Ok((t, f)) => {
                tracks += t;
                fields += f;
            }
            Err(e) => return Ok((tracks, fields, Some(e.to_string().trim_start_matches("invalid input: ").to_string()))),
        }
    }
    conn.execute("DELETE FROM serato_sync_queue", [])?;
    Ok((tracks, fields, None))
}

/// The last write-through result, for Settings.
pub fn last(conn: &Connection) -> Result<Option<Value>> {
    Ok(db::get_setting(conn, "file_sync_last")?.and_then(|r| serde_json::from_str(&r).ok()))
}
