//! Missing tracks: find where moved or renamed songs went, and relink them
//! after the DJ approves.
//!
//! When a file is moved or renamed outside the app, the next scan marks the
//! old catalogue entry `missing` and adds the file at its new place as a new
//! entry. The old entry still holds the DJ's crates, edits, tags, history and
//! analysis. Relinking points the old entry at the new location and folds the
//! new entry into it, so nothing the DJ built is lost.
//!
//! * Only the catalogue changes. Music files and Serato's files are not touched.
//! * Every match shows its evidence (identical contents, audio fingerprint,
//!   size, file name, artist/title, duration). Nothing is relinked without an
//!   explicit approval of each pair.
//! * Each relink stores the old entry's previous location so it can be undone.
use crate::db::now_ms;
use crate::error::{invalid, Error, Result};
use crate::fpmatch;
use crate::text::fold;
use rusqlite::types::Value as SqlValue;
use rusqlite::{params, params_from_iter, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone)]
struct T {
    id: i64,
    path: String,
    name: String,
    size: i64,
    duration: Option<i64>,
    work_key: Option<String>,
    hash: Option<String>,
    first_seen: i64,
    last_seen: i64,
    /// End of the last scan that saw this file (falls back to last_seen).
    seen_until: i64,
    artist: Option<String>,
    title: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Candidate {
    pub id: i64,
    pub path: String,
    pub score: i64,
    pub confidence: String,
    pub reasons: Vec<String>,
    /// The new location was already in the library before the old one went
    /// missing (so this is a copy you kept, not a fresh move).
    pub older_copy: bool,
    pub audio_similarity: Option<f64>,
}

#[derive(Debug, Clone, Serialize)]
pub struct MissingTrack {
    pub id: i64,
    pub artist: Option<String>,
    pub title: Option<String>,
    pub old_path: String,
    pub last_seen_at: i64,
    pub crates: i64,
    pub has_edits: bool,
    pub plays: i64,
    pub candidates: Vec<Candidate>,
}

fn load(conn: &Connection, presence: &str) -> Result<Vec<T>> {
    let mut stmt = conn.prepare(
        "SELECT t.id, t.path, t.file_name, t.file_size, t.duration_ms, t.work_key, t.content_hash, t.first_seen_at, t.last_seen_at,
                COALESCE(u.artist, t.artist), COALESCE(u.title, t.title),
                COALESCE((SELECT s.finished_at FROM scans s WHERE s.id=t.last_scan_id), t.last_seen_at)
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id
         WHERE t.presence=?1 AND t.removed_at IS NULL",
    )?;
    let rows = stmt
        .query_map(params![presence], |r| {
            Ok(T {
                id: r.get(0)?,
                path: r.get(1)?,
                name: fold(&r.get::<_, String>(2)?),
                size: r.get(3)?,
                duration: r.get(4)?,
                work_key: r.get(5)?,
                hash: r.get(6)?,
                first_seen: r.get(7)?,
                last_seen: r.get(8)?,
                artist: r.get(9)?,
                title: r.get(10)?,
                seen_until: r.get(11)?,
            })
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(rows)
}

fn score(conn: &Connection, old: &T, new: &T, with_audio: bool) -> Result<Candidate> {
    let mut s = 0i64;
    let mut why = vec![];
    if let (Some(a), Some(b)) = (&old.hash, &new.hash) {
        if a == b {
            s += 100;
            why.push("Identical file contents (full-file hash matches)".to_string());
        }
    }
    if old.size == new.size {
        s += 30;
        why.push("Same file size, to the byte".into());
    }
    if old.name == new.name {
        s += 30;
        why.push("Same file name".into());
    }
    if old.work_key.is_some() && old.work_key == new.work_key {
        s += 20;
        why.push("Same artist and title".into());
    }
    match (old.duration, new.duration) {
        (Some(a), Some(b)) if (a - b).abs() <= 1_500 => {
            s += 15;
            why.push("Same length".into());
        }
        (Some(a), Some(b)) if (a - b).abs() > 5_000 => {
            s -= 40;
            why.push(format!("Length differs by {} s", (a - b).abs() / 1000));
        }
        _ => {}
    }
    let older_copy = new.first_seen <= old.seen_until;
    if !older_copy {
        s += 10;
        why.push("Appeared after the old location went missing".into());
    }
    let mut sim = None;
    if with_audio {
        sim = fpmatch::compare_tracks(conn, old.id, new.id)?;
        if let Some(v) = sim {
            if v >= fpmatch::SAME_RECORDING {
                s += 60;
            } else if v < 0.75 {
                s -= 40;
            }
            why.push(format!(
                "Audio fingerprint: {} ({:.0}% match)",
                fpmatch::describe(v),
                v * 100.0
            ));
        }
    }
    let confidence = if s >= 90 {
        "high"
    } else if s >= 50 {
        "medium"
    } else {
        "low"
    };
    Ok(Candidate {
        id: new.id,
        path: new.path.clone(),
        score: s,
        confidence: confidence.into(),
        reasons: why,
        older_copy,
        audio_similarity: sim,
    })
}

/// Missing tracks with their likely new locations, best first.
pub fn candidates(conn: &Connection, limit: usize) -> Result<Vec<MissingTrack>> {
    let missing = load(conn, "missing")?;
    let present = load(conn, "present")?;
    let mut by_hash: HashMap<&str, Vec<usize>> = HashMap::new();
    let mut by_name: HashMap<&str, Vec<usize>> = HashMap::new();
    let mut by_size: HashMap<i64, Vec<usize>> = HashMap::new();
    let mut by_work: HashMap<&str, Vec<usize>> = HashMap::new();
    for (i, p) in present.iter().enumerate() {
        if let Some(h) = &p.hash {
            by_hash.entry(h.as_str()).or_default().push(i);
        }
        by_name.entry(p.name.as_str()).or_default().push(i);
        by_size.entry(p.size).or_default().push(i);
        if let Some(w) = &p.work_key {
            by_work.entry(w.as_str()).or_default().push(i);
        }
    }
    let mut out = vec![];
    for old in missing.iter().take(limit) {
        let mut pool: HashSet<usize> = HashSet::new();
        if let Some(h) = &old.hash {
            pool.extend(by_hash.get(h.as_str()).into_iter().flatten());
        }
        pool.extend(by_name.get(old.name.as_str()).into_iter().flatten());
        pool.extend(by_size.get(&old.size).into_iter().flatten());
        if let Some(w) = &old.work_key {
            pool.extend(by_work.get(w.as_str()).into_iter().flatten());
        }
        // Cheap scores first, then the audio comparison for the best few.
        let mut cands: Vec<Candidate> = vec![];
        let mut pre: Vec<(i64, usize)> = vec![];
        for &i in &pool {
            pre.push((score(conn, old, &present[i], false)?.score, i));
        }
        pre.sort_by(|a, b| b.0.cmp(&a.0).then(present[a.1].id.cmp(&present[b.1].id)));
        for (_, i) in pre.into_iter().take(5) {
            let c = score(conn, old, &present[i], true)?;
            if c.score >= 35 {
                cands.push(c);
            }
        }
        cands.sort_by(|a, b| b.score.cmp(&a.score).then(a.id.cmp(&b.id)));
        let crates: i64 = conn.query_row(
            "SELECT COUNT(*) FROM crate_tracks WHERE track_id=?1 AND mode='include'",
            params![old.id],
            |r| r.get(0),
        )?;
        let has_edits: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM track_user WHERE track_id=?1) OR EXISTS(SELECT 1 FROM track_tags WHERE track_id=?1)",
            params![old.id],
            |r| r.get(0),
        )?;
        let plays: i64 = conn.query_row(
            "SELECT COUNT(*) FROM play_history WHERE track_id=?1",
            params![old.id],
            |r| r.get(0),
        )?;
        out.push(MissingTrack {
            id: old.id,
            artist: old.artist.clone(),
            title: old.title.clone(),
            old_path: old.path.clone(),
            last_seen_at: old.last_seen,
            crates,
            has_edits,
            plays,
            candidates: cands,
        });
    }
    // Tracks with a confident match first, then the rest.
    out.sort_by(|a, b| {
        let sa = a.candidates.first().map(|c| c.score).unwrap_or(-1000);
        let sb = b.candidates.first().map(|c| c.score).unwrap_or(-1000);
        sb.cmp(&sa).then(a.old_path.cmp(&b.old_path))
    });
    Ok(out)
}

#[derive(Debug, Clone, Deserialize)]
pub struct Pair {
    /// The missing catalogue entry (keeps its id, crates, edits and history).
    pub old_id: i64,
    /// The entry at the new location (folded into the old one).
    pub new_id: i64,
}

fn columns(conn: &Connection, table: &str) -> Result<Vec<String>> {
    let mut stmt = conn.prepare(&format!("PRAGMA table_info({table})"))?;
    let cols = stmt
        .query_map([], |r| r.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(cols)
}

/// File-derived columns of `tracks` (everything except identity and first-seen).
fn file_columns(conn: &Connection) -> Result<Vec<String>> {
    Ok(columns(conn, "tracks")?
        .into_iter()
        .filter(|c| !matches!(c.as_str(), "id" | "uid" | "first_seen_at"))
        .collect())
}

fn row_values(conn: &Connection, id: i64, cols: &[String]) -> Result<Vec<SqlValue>> {
    let sql = format!("SELECT {} FROM tracks WHERE id=?1", cols.join(","));
    let v = conn.query_row(&sql, params![id], |r| {
        (0..cols.len())
            .map(|i| r.get::<_, SqlValue>(i))
            .collect::<rusqlite::Result<Vec<_>>>()
    })?;
    Ok(v)
}

fn to_json(v: &SqlValue) -> Value {
    match v {
        SqlValue::Null => Value::Null,
        SqlValue::Integer(i) => json!(i),
        SqlValue::Real(f) => json!(f),
        SqlValue::Text(s) => json!(s),
        SqlValue::Blob(_) => Value::Null,
    }
}

fn from_json(v: &Value) -> SqlValue {
    match v {
        Value::Null => SqlValue::Null,
        Value::Bool(b) => SqlValue::Integer(*b as i64),
        Value::Number(n) => n
            .as_i64()
            .map(SqlValue::Integer)
            .unwrap_or_else(|| SqlValue::Real(n.as_f64().unwrap_or(0.0))),
        Value::String(s) => SqlValue::Text(s.clone()),
        _ => SqlValue::Null,
    }
}

fn set_row(conn: &Connection, id: i64, cols: &[String], vals: Vec<SqlValue>) -> Result<()> {
    let sets: Vec<String> = cols
        .iter()
        .enumerate()
        .map(|(i, c)| format!("{c}=?{}", i + 1))
        .collect();
    let sql = format!(
        "UPDATE tracks SET {} WHERE id=?{}",
        sets.join(","),
        cols.len() + 1
    );
    let mut all = vals;
    all.push(SqlValue::Integer(id));
    conn.execute(&sql, params_from_iter(all))?;
    Ok(())
}

/// Fold everything the new entry has into the old one, then delete the new
/// entry. History-like tables move over; per-file results prefer the new
/// file's fresh ones.
fn fold_into(conn: &Connection, old: i64, new: i64) -> Result<()> {
    conn.execute("INSERT OR IGNORE INTO crate_tracks(crate_id, track_id, mode, position, added_at) SELECT crate_id, ?1, mode, position, added_at FROM crate_tracks WHERE track_id=?2", params![old, new])?;
    conn.execute("INSERT OR IGNORE INTO track_tags(track_id, tag_id) SELECT ?1, tag_id FROM track_tags WHERE track_id=?2", params![old, new])?;
    let new_has_user: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM track_user WHERE track_id=?1)",
        params![new],
        |r| r.get(0),
    )?;
    if new_has_user {
        conn.execute(
            "INSERT OR IGNORE INTO track_user(track_id, updated_at) VALUES (?1, ?2)",
            params![old, now_ms()],
        )?;
        for col in columns(conn, "track_user")? {
            if col == "track_id" || col == "updated_at" {
                continue;
            }
            conn.execute(
                &format!("UPDATE track_user SET {col} = (SELECT {col} FROM track_user WHERE track_id=?2) WHERE track_id=?1 AND {col} IS NULL"),
                params![old, new],
            )?;
        }
    }
    let new_analysis: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM analysis WHERE track_id=?1)",
        params![new],
        |r| r.get(0),
    )?;
    if new_analysis {
        conn.execute("DELETE FROM analysis WHERE track_id=?1", params![old])?;
        conn.execute(
            "UPDATE analysis SET track_id=?1 WHERE track_id=?2",
            params![old, new],
        )?;
    }
    conn.execute(
        "DELETE FROM worker_results WHERE track_id=?1 AND task IN (SELECT task FROM worker_results WHERE track_id=?2)",
        params![old, new],
    )?;
    conn.execute(
        "UPDATE worker_results SET track_id=?1 WHERE track_id=?2",
        params![old, new],
    )?;
    for t in [
        "play_history",
        "gig_events",
        "change_log",
        "file_ops",
        "op_journal",
        "serato_tracks",
    ] {
        conn.execute(
            &format!("UPDATE {t} SET track_id=?1 WHERE track_id=?2"),
            params![old, new],
        )?;
    }
    conn.execute(
        "UPDATE discovery SET owned_track_id=?1 WHERE owned_track_id=?2",
        params![old, new],
    )?;
    conn.execute("DELETE FROM tracks WHERE id=?1", params![new])?;
    Ok(())
}

/// Relink approved pairs. Each pair is checked again: the old entry must
/// still be missing and the new file must still exist.
pub fn apply(conn: &Connection, pairs: &[Pair]) -> Result<Value> {
    if pairs.is_empty() {
        return invalid("choose at least one match to relink");
    }
    let mut seen_old = HashSet::new();
    let mut seen_new = HashSet::new();
    for p in pairs {
        if p.old_id == p.new_id || !seen_old.insert(p.old_id) || !seen_new.insert(p.new_id) {
            return invalid("each missing track and each new location can be used once");
        }
    }
    let cols = file_columns(conn)?;
    let mut done = vec![];
    let mut skipped = vec![];
    for p in pairs {
        let old: Option<(String, String, Option<i64>)> = conn
            .query_row(
                "SELECT presence, path, removed_at FROM tracks WHERE id=?1",
                params![p.old_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        let new: Option<(String, String)> = conn
            .query_row(
                "SELECT presence, path FROM tracks WHERE id=?1",
                params![p.new_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        let (Some((op, old_path, removed)), Some((np, new_path))) = (old, new) else {
            skipped.push(json!({"old_id": p.old_id, "new_id": p.new_id, "reason": "No longer in the catalogue"}));
            continue;
        };
        if op != "missing" || removed.is_some() {
            skipped.push(json!({"old_id": p.old_id, "new_id": p.new_id, "reason": "The old entry is no longer missing"}));
            continue;
        }
        if np != "present" || !std::path::Path::new(&new_path).is_file() {
            skipped.push(json!({"old_id": p.old_id, "new_id": p.new_id, "reason": "The file at the new location is gone"}));
            continue;
        }
        let evidence = {
            let o = load_one(conn, p.old_id)?;
            let n = load_one(conn, p.new_id)?;
            score(conn, &o, &n, true)?.reasons.join("; ")
        };
        let tx = conn.unchecked_transaction()?;
        let before = row_values(&tx, p.old_id, &cols)?;
        let mut snap = Map::new();
        for (c, v) in cols.iter().zip(before.iter()) {
            snap.insert(c.clone(), to_json(v));
        }
        let after = row_values(&tx, p.new_id, &cols)?;
        fold_into(&tx, p.old_id, p.new_id)?;
        set_row(&tx, p.old_id, &cols, after)?;
        tx.execute(
            "UPDATE tracks SET presence='present', removed_at=NULL WHERE id=?1",
            params![p.old_id],
        )?;
        tx.execute(
            "INSERT INTO relinks(track_id, old_path, new_path, old_row_json, evidence, at) VALUES (?1,?2,?3,?4,?5,?6)",
            params![p.old_id, old_path, new_path, Value::Object(snap).to_string(), evidence, now_ms()],
        )?;
        tx.commit()?;
        done.push(json!({"track_id": p.old_id, "old_path": old_path, "new_path": new_path}));
    }
    Ok(json!({
        "relinked": done, "skipped": skipped,
        "note": "Only the DJ Assistant catalogue changed. Your music files and Serato's crates were not touched; Serato may still show these tracks as missing until it is pointed at the new locations."
    }))
}

fn load_one(conn: &Connection, id: i64) -> Result<T> {
    conn.query_row(
        "SELECT t.id, t.path, t.file_name, t.file_size, t.duration_ms, t.work_key, t.content_hash, t.first_seen_at, t.last_seen_at,
                COALESCE(u.artist, t.artist), COALESCE(u.title, t.title),
                COALESCE((SELECT s.finished_at FROM scans s WHERE s.id=t.last_scan_id), t.last_seen_at)
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
        params![id],
        |r| {
            Ok(T {
                id: r.get(0)?,
                path: r.get(1)?,
                name: fold(&r.get::<_, String>(2)?),
                size: r.get(3)?,
                duration: r.get(4)?,
                work_key: r.get(5)?,
                hash: r.get(6)?,
                first_seen: r.get(7)?,
                last_seen: r.get(8)?,
                artist: r.get(9)?,
                title: r.get(10)?,
                seen_until: r.get(11)?,
            })
        },
    )
    .optional()?
    .ok_or_else(|| Error::NotFound(format!("track {id}")))
}

/// Recent relinks, newest first.
pub fn history(conn: &Connection, limit: i64) -> Result<Vec<Value>> {
    let mut stmt = conn.prepare(
        "SELECT id, track_id, old_path, new_path, evidence, at, undone_at FROM relinks ORDER BY id DESC LIMIT ?1",
    )?;
    let v = stmt
        .query_map(params![limit], |r| {
            Ok(json!({"id": r.get::<_, i64>(0)?, "track_id": r.get::<_, i64>(1)?, "old_path": r.get::<_, String>(2)?,
                "new_path": r.get::<_, String>(3)?, "evidence": r.get::<_, Option<String>>(4)?, "at": r.get::<_, i64>(5)?,
                "undone_at": r.get::<_, Option<i64>>(6)?}))
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

/// Point a relinked entry back at its old (missing) location. The file at the
/// new location is picked up again as a separate entry by the next scan.
pub fn undo(conn: &Connection, relink_id: i64) -> Result<()> {
    let (track_id, new_path, json_s, undone): (i64, String, String, Option<i64>) = conn
        .query_row(
            "SELECT track_id, new_path, old_row_json, undone_at FROM relinks WHERE id=?1",
            params![relink_id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?
        .ok_or_else(|| Error::NotFound("relink".into()))?;
    if undone.is_some() {
        return invalid("this relink was already undone");
    }
    let cur: String = conn.query_row(
        "SELECT path FROM tracks WHERE id=?1",
        params![track_id],
        |r| r.get(0),
    )?;
    if cur != new_path {
        return invalid("this track has moved again since it was relinked, so the relink can't be undone safely");
    }
    let snap: Map<String, Value> = serde_json::from_str(&json_s)
        .map_err(|e| Error::Invalid(format!("relink record is damaged: {e}")))?;
    let old_key = snap.get("path_key").and_then(|v| v.as_str()).unwrap_or("");
    let clash: Option<i64> = conn
        .query_row(
            "SELECT id FROM tracks WHERE path_key=?1 AND id<>?2",
            params![old_key, track_id],
            |r| r.get(0),
        )
        .optional()?;
    if clash.is_some() {
        return invalid("a file is back at the old location and is already in the library, so the relink can't be undone");
    }
    let cols: Vec<String> = file_columns(conn)?
        .into_iter()
        .filter(|c| snap.contains_key(c))
        .collect();
    let vals: Vec<SqlValue> = cols.iter().map(|c| from_json(&snap[c])).collect();
    let tx = conn.unchecked_transaction()?;
    set_row(&tx, track_id, &cols, vals)?;
    tx.execute(
        "UPDATE tracks SET presence='missing' WHERE id=?1",
        params![track_id],
    )?;
    tx.execute(
        "UPDATE relinks SET undone_at=?1 WHERE id=?2",
        params![now_ms(), relink_id],
    )?;
    tx.commit()?;
    Ok(())
}
