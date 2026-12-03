//! Metadata suggestions. Three kinds of value are always kept apart:
//! the file's own tags (tracks), the DJ's catalogue values (track_user) and
//! suggestions (this table). Accepting a suggestion only writes track_user.
use crate::db::now_ms;
use crate::error::{invalid, Error, Result};
use crate::library::{self, UserFieldsPatch};
use crate::online::{CatalogMatch, MbRecording, Online, Secrets};
use crate::text::{base_artist, base_title, fold};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use std::collections::HashMap;

pub const FIELDS: &[&str] = &[
    "title",
    "artist",
    "album",
    "genre",
    "year",
    "original_year",
    "bpm",
    "key",
    "version_label",
    "record_label",
];

#[allow(clippy::too_many_arguments)]
pub fn insert(
    conn: &Connection,
    track_id: i64,
    field: &str,
    current: Option<&str>,
    value: &str,
    source: &str,
    evidence: &str,
    confidence: f64,
) -> Result<()> {
    if !FIELDS.contains(&field) || value.trim().is_empty() {
        return Ok(());
    }
    if current
        .map(|c| fold(c.trim()) == fold(value.trim()))
        .unwrap_or(false)
    {
        return Ok(());
    }
    conn.execute(
        "INSERT INTO suggestions (track_id, field, current_value, suggested_value, source, evidence, confidence, status, created_at)
         VALUES (?1,?2,?3,?4,?5,?6,?7,'pending',?8)
         ON CONFLICT(track_id, field, suggested_value, source) DO UPDATE SET current_value=excluded.current_value, evidence=excluded.evidence, confidence=excluded.confidence",
        params![track_id, field, current, value.trim(), source, evidence, confidence.clamp(0.0, 1.0), now_ms()],
    )?;
    Ok(())
}

#[derive(Debug, Clone, Serialize)]
pub struct Suggestion {
    pub id: i64,
    pub track_id: i64,
    pub track: String,
    pub field: String,
    pub current_value: Option<String>,
    pub suggested_value: String,
    pub source: String,
    pub evidence: Option<String>,
    pub confidence: Option<f64>,
    pub status: String,
    pub created_at: i64,
}

pub fn list(
    conn: &Connection,
    status: Option<&str>,
    track_id: Option<i64>,
    limit: i64,
) -> Result<Vec<Suggestion>> {
    let mut stmt = conn.prepare(
        "SELECT s.id, s.track_id, COALESCE(COALESCE(u.artist, t.artist) || ' — ', '') || COALESCE(u.title, t.title, t.file_name), s.field, s.current_value,
                s.suggested_value, s.source, s.evidence, s.confidence, s.status, s.created_at
         FROM suggestions s JOIN tracks t ON t.id=s.track_id LEFT JOIN track_user u ON u.track_id=t.id
         WHERE (?1 IS NULL OR s.status=?1) AND (?2 IS NULL OR s.track_id=?2)
         ORDER BY s.status='pending' DESC, s.confidence DESC, s.id LIMIT ?3",
    )?;
    let v = stmt
        .query_map(params![status, track_id, limit.clamp(1, 5000)], |r| {
            Ok(Suggestion {
                id: r.get(0)?,
                track_id: r.get(1)?,
                track: r.get(2)?,
                field: r.get(3)?,
                current_value: r.get(4)?,
                suggested_value: r.get(5)?,
                source: r.get(6)?,
                evidence: r.get(7)?,
                confidence: r.get(8)?,
                status: r.get(9)?,
                created_at: r.get(10)?,
            })
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

pub fn counts(conn: &Connection) -> Result<serde_json::Value> {
    let mut stmt = conn.prepare("SELECT status, COUNT(*) FROM suggestions GROUP BY status")?;
    let mut m = serde_json::Map::new();
    for row in stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))? {
        let (k, v) = row?;
        m.insert(k, v.into());
    }
    Ok(serde_json::Value::Object(m))
}

/// Accept a suggestion (optionally with an edited value) into the catalogue.
pub fn accept(conn: &Connection, id: i64, edited: Option<&str>) -> Result<()> {
    accept_by(conn, id, edited, "you")
}

/// Accept, recording who decided: 'you' for the DJ's own approvals and
/// 'auto' for the Analyse job (2.x `accept(by:)`).
pub fn accept_by(conn: &Connection, id: i64, edited: Option<&str>, by: &str) -> Result<()> {
    let (track_id, field, value): (i64, String, String) = conn
        .query_row(
            "SELECT track_id, field, suggested_value FROM suggestions WHERE id=?1",
            params![id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()?
        .ok_or_else(|| Error::NotFound("suggestion".into()))?;
    let v = edited.map(|s| s.trim().to_string()).unwrap_or(value);
    if v.is_empty() {
        return invalid("value is empty");
    }
    let mut p = UserFieldsPatch::default();
    let num = |s: &str| {
        s.parse::<f64>()
            .map_err(|_| Error::Invalid(format!("'{s}' is not a number")))
    };
    match field.as_str() {
        "title" => p.title = Some(Some(v)),
        "artist" => p.artist = Some(Some(v)),
        "album" => p.album = Some(Some(v)),
        "genre" => p.genre = Some(Some(v)),
        "year" => p.year = Some(Some(num(&v)? as i64)),
        "original_year" => p.original_year = Some(Some(num(&v)? as i64)),
        "bpm" => p.bpm = Some(Some(num(&v)?)),
        "key" => p.key = Some(Some(v)),
        "version_label" => p.version_label = Some(Some(v)),
        "record_label" => p.record_label = Some(Some(v)),
        _ => return invalid("unknown field"),
    }
    // Remember exactly what "yours" held before, so undo can put it back.
    let col = user_column(&field)?;
    let previous: Option<String> = conn
        .query_row(&format!("SELECT CAST({col} AS TEXT) FROM track_user WHERE track_id=?1"), params![track_id], |r| r.get(0))
        .optional()?
        .flatten();
    library::update_user_fields(conn, &[track_id], &p)?;
    let applied: Option<String> = conn
        .query_row(&format!("SELECT CAST({col} AS TEXT) FROM track_user WHERE track_id=?1"), params![track_id], |r| r.get(0))
        .optional()?
        .flatten();
    conn.execute(
        "INSERT OR REPLACE INTO suggestion_decisions(suggestion_id, track_id, field, had_override, previous_value, applied_value, decided_by, at, undone_at) VALUES (?1,?2,?3,?4,?5,?6,?8,?7,NULL)",
        params![id, track_id, field, previous.is_some(), previous, applied, now_ms(), by],
    )?;
    conn.execute(
        "UPDATE suggestions SET status='accepted', decided_at=?2 WHERE id=?1",
        params![id, now_ms()],
    )?;
    // Other pending suggestions for the same field are now superseded.
    conn.execute(
        "UPDATE suggestions SET status='rejected', decided_at=?3 WHERE track_id=?1 AND field=?2 AND status='pending' AND id<>?4",
        params![track_id, field, now_ms(), id],
    )?;
    Ok(())
}

pub fn reject(conn: &Connection, id: i64) -> Result<()> {
    let n = conn.execute(
        "UPDATE suggestions SET status='rejected', decided_at=?2 WHERE id=?1",
        params![id, now_ms()],
    )?;
    if n == 0 {
        return Err(Error::NotFound("suggestion".into()));
    }
    Ok(())
}

/// The `track_user` column a suggestion field lands in (fixed whitelist).
fn user_column(field: &str) -> Result<&'static str> {
    Ok(match field {
        "title" => "title",
        "artist" => "artist",
        "album" => "album",
        "genre" => "genre",
        "year" => "year",
        "original_year" => "original_year",
        "bpm" => "bpm",
        "key" => "musical_key",
        "version_label" => "version_label",
        "record_label" => "record_label",
        _ => return invalid("unknown field"),
    })
}

/// Undo a decision. For an approved suggestion the value you had before is
/// put back exactly (or cleared if you had none) — unless you have changed
/// that value since, in which case your newer value is kept.
pub fn reset(conn: &Connection, id: i64) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    let dec: Option<(i64, String, Option<String>, Option<String>)> = tx
        .query_row(
            "SELECT d.track_id, d.field, d.previous_value, d.applied_value FROM suggestion_decisions d JOIN suggestions s ON s.id=d.suggestion_id \
             WHERE d.suggestion_id=?1 AND d.undone_at IS NULL AND s.status='accepted'",
            params![id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    if let Some((track_id, field, previous, applied)) = dec {
        let col = user_column(&field)?;
        let now: Option<String> = tx
            .query_row(&format!("SELECT CAST({col} AS TEXT) FROM track_user WHERE track_id=?1"), params![track_id], |r| r.get(0))
            .optional()?
            .flatten();
        if now == applied {
            tx.execute(&format!("UPDATE track_user SET {col}=?2, updated_at=?3 WHERE track_id=?1"), params![track_id, previous, now_ms()])?;
        }
        tx.execute("UPDATE suggestion_decisions SET undone_at=?2 WHERE suggestion_id=?1", params![id, now_ms()])?;
    }
    tx.execute(
        "UPDATE suggestions SET status='pending', decided_at=NULL WHERE id=?1",
        params![id],
    )?;
    tx.commit()?;
    Ok(())
}

/// Who decided each accepted suggestion: 'you' or 'auto' (missing: it was
/// accepted before decisions were recorded, so no exact undo).
pub fn decided_by(conn: &Connection, ids: &[i64]) -> Result<std::collections::HashMap<i64, String>> {
    let mut out = std::collections::HashMap::new();
    for part in ids.chunks(500) {
        let q = vec!["?"; part.len()].join(",");
        let mut st = conn.prepare(&format!(
            "SELECT suggestion_id, decided_by FROM suggestion_decisions WHERE undone_at IS NULL AND suggestion_id IN ({q})"
        ))?;
        for r in st.query_map(rusqlite::params_from_iter(part.iter()), |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))? {
            let (k, v) = r?;
            out.insert(k, v);
        }
    }
    Ok(out)
}

/// 2.x undo: the catalogue value goes back to exactly what it was, and the
/// suggestion is pending again. Refused when the value was changed since.
pub fn undo(conn: &Connection, id: i64) -> Result<()> {
    let dec: Option<(i64, String, Option<String>, Option<String>)> = conn
        .query_row(
            "SELECT d.track_id, d.field, d.previous_value, d.applied_value FROM suggestion_decisions d JOIN suggestions s ON s.id=d.suggestion_id \
             WHERE d.suggestion_id=?1 AND d.undone_at IS NULL AND s.status='accepted'",
            params![id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    let Some((track_id, field, previous, applied)) = dec else {
        return invalid("This was accepted before DJ Assistant kept the previous value, so it can't be undone exactly. Edit the track instead.");
    };
    let col = user_column(&field)?;
    let now: Option<String> = conn
        .query_row(&format!("SELECT CAST({col} AS TEXT) FROM track_user WHERE track_id=?1"), params![track_id], |r| r.get(0))
        .optional()?
        .flatten();
    if now != applied {
        return invalid(format!("The {field} has been changed since this was accepted, so it was left as it is."));
    }
    let mut p = UserFieldsPatch::default();
    let num = |s: &Option<String>| s.as_deref().and_then(|v| v.parse::<f64>().ok());
    match field.as_str() {
        "title" => p.title = Some(previous.clone()),
        "artist" => p.artist = Some(previous.clone()),
        "album" => p.album = Some(previous.clone()),
        "genre" => p.genre = Some(previous.clone()),
        "year" => p.year = Some(num(&previous).map(|v| v as i64)),
        "original_year" => p.original_year = Some(num(&previous).map(|v| v as i64)),
        "bpm" => p.bpm = Some(num(&previous)),
        "key" => p.key = Some(previous.clone()),
        "version_label" => p.version_label = Some(previous.clone()),
        "record_label" => p.record_label = Some(previous.clone()),
        _ => return invalid("unknown field"),
    }
    library::update_user_fields(conn, &[track_id], &p)?;
    conn.execute("UPDATE suggestions SET status='pending', decided_at=NULL WHERE id=?1", params![id])?;
    conn.execute("UPDATE suggestion_decisions SET undone_at=?2 WHERE suggestion_id=?1", params![id, now_ms()])?;
    Ok(())
}

/// "Back to review": a rejected suggestion is pending again.
pub fn back_to_review(conn: &Connection, id: i64) -> Result<()> {
    conn.execute("UPDATE suggestions SET status='pending', decided_at=NULL WHERE id=?1", params![id])?;
    Ok(())
}

fn still_pending(conn: &Connection, id: i64) -> bool {
    conn.query_row("SELECT status='pending' FROM suggestions WHERE id=?1", params![id], |r| r.get::<_, bool>(0))
        .unwrap_or(false)
}

/// Runs `f` on each id; returns (done, failed).
pub fn many(conn: &Connection, ids: &[i64], f: impl Fn(&Connection, i64) -> Result<bool>) -> (usize, usize) {
    let (mut ok, mut failed) = (0, 0);
    for &id in ids {
        match f(conn, id) {
            Ok(true) => ok += 1,
            Ok(false) => {}
            Err(_) => failed += 1,
        }
    }
    (ok, failed)
}

pub fn accept_many(conn: &Connection, ids: &[i64]) -> (usize, usize) {
    many(conn, ids, |c, id| {
        if !still_pending(c, id) {
            return Ok(false);
        }
        accept_by(c, id, None, "you").map(|_| true)
    })
}

pub fn reject_many(conn: &Connection, ids: &[i64]) -> (usize, usize) {
    many(conn, ids, |c, id| {
        if !still_pending(c, id) {
            return Ok(false);
        }
        reject(c, id).map(|_| true)
    })
}

pub fn undo_many(conn: &Connection, ids: &[i64]) -> (usize, usize) {
    many(conn, ids, |c, id| undo(c, id).map(|_| true))
}

/// Undoes every automatic change still in place and unchanged.
pub fn undo_auto(conn: &Connection) -> Result<(usize, usize)> {
    let ids: Vec<i64> = conn
        .prepare(
            "SELECT d.suggestion_id FROM suggestion_decisions d JOIN suggestions s ON s.id=d.suggestion_id \
             WHERE d.decided_by='auto' AND d.undone_at IS NULL AND s.status='accepted' ORDER BY d.at DESC",
        )?
        .query_map([], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?;
    Ok(undo_many(conn, &ids))
}

#[cfg(test)]
mod undo_tests {
    use super::*;

    #[test]
    fn undo_restores_the_exact_previous_value() {
        let c = crate::db::open_in_memory().unwrap();
        c.execute_batch(
            "INSERT INTO library_roots(id, path, path_key, added_at) VALUES (1,'/m','/m',0);
             INSERT INTO tracks(id, uid, root_id, path, path_key, rel_path, file_name, extension, file_size, read_status, first_seen_at, last_seen_at)
               VALUES (1,'u',1,'/m/a.mp3','/m/a.mp3','a.mp3','a.mp3','mp3',1,'ok',0,0);
             INSERT INTO track_user(track_id, genre, updated_at) VALUES (1, 'Afro House', 0);
             INSERT INTO suggestions(id, track_id, field, suggested_value, source, status, created_at) VALUES (10, 1, 'genre', 'House', 'test', 'pending', 0);
             INSERT INTO suggestions(id, track_id, field, suggested_value, source, status, created_at) VALUES (11, 1, 'bpm', '124', 'test', 'pending', 0);",
        )
        .unwrap();
        let get = |col: &str| -> Option<String> { c.query_row(&format!("SELECT CAST({col} AS TEXT) FROM track_user WHERE track_id=1"), [], |r| r.get(0)).unwrap() };
        accept(&c, 10, None).unwrap();
        assert_eq!(get("genre").as_deref(), Some("House"));
        reset(&c, 10).unwrap();
        assert_eq!(get("genre").as_deref(), Some("Afro House"), "previous value restored");
        // No previous value: undo clears it again.
        accept(&c, 11, None).unwrap();
        assert!(get("bpm").is_some());
        reset(&c, 11).unwrap();
        assert_eq!(get("bpm"), None);
        // Changed by you after approving: your newer value is kept.
        accept(&c, 10, None).unwrap();
        c.execute("UPDATE track_user SET genre='Deep House' WHERE track_id=1", []).unwrap();
        reset(&c, 10).unwrap();
        assert_eq!(get("genre").as_deref(), Some("Deep House"));
    }
}

fn strip_track_number(s: &str) -> &str {
    let t = s.trim_start();
    let digits = t.chars().take_while(|c| c.is_ascii_digit()).count();
    if (1..=3).contains(&digits) {
        let rest = &t[digits..];
        let rest = rest.trim_start_matches(['.', ')', '-', '_', ' ']);
        if !rest.is_empty() && rest.len() < t.len() {
            return rest;
        }
    }
    t
}

/// Parse "Artist - Title (Version)" style file names.
pub fn parse_filename(stem: &str) -> Option<(String, String)> {
    let cleaned = stem.replace('_', " ");
    let s = strip_track_number(&cleaned);
    for sep in [" - ", " – ", " — "] {
        if let Some((a, t)) = s.split_once(sep) {
            let (a, t) = (a.trim(), t.trim());
            if !a.is_empty() && !t.is_empty() {
                return Some((a.to_string(), t.to_string()));
            }
        }
    }
    None
}

pub(crate) fn year_in(s: &str) -> Option<i64> {
    let b = s.as_bytes();
    for i in 0..b.len().saturating_sub(5) {
        if (b[i] == b'(' || b[i] == b'[')
            && b[i + 1..i + 5].iter().all(|c| c.is_ascii_digit())
            && (b[i + 5] == b')' || b[i + 5] == b']')
        {
            let y: i64 = s[i + 1..i + 5].parse().ok()?;
            if (1900..=2100).contains(&y) {
                return Some(y);
            }
        }
    }
    None
}

const KNOWN_GENRES: &[&str] = &[
    "afrobeats",
    "afrobeat",
    "afro house",
    "amapiano",
    "house",
    "deep house",
    "tech house",
    "techno",
    "hip hop",
    "hip-hop",
    "rap",
    "r&b",
    "rnb",
    "pop",
    "dancehall",
    "reggae",
    "reggaeton",
    "latin",
    "soca",
    "gospel",
    "jazz",
    "soul",
    "funk",
    "disco",
    "drum & bass",
    "dnb",
    "dubstep",
    "trap",
    "edm",
    "garage",
    "uk garage",
    "kwaito",
    "gqom",
    "bongo flava",
    "zouk",
    "kizomba",
    "rock",
    "country",
    "ambient",
    "lounge",
    "throwbacks",
    "open format",
];

/// Local, offline suggestions: file-name parsing, folder genres, years in
/// names and consistent spellings. Returns how many were created or updated.
pub fn generate_local(conn: &Connection) -> Result<usize> {
    let before: i64 = conn.query_row("SELECT COUNT(*) FROM suggestions", [], |r| r.get(0))?;
    struct Row {
        id: i64,
        title: Option<String>,
        artist: Option<String>,
        genre: Option<String>,
        year: Option<i64>,
        file_name: String,
        rel: String,
    }
    let mut stmt = conn.prepare(
        "SELECT t.id, COALESCE(u.title, t.title), COALESCE(u.artist, t.artist), COALESCE(u.genre, t.genre), COALESCE(u.year, t.year), t.file_name, t.rel_path
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.presence='present' AND t.read_status='ok'",
    )?;
    let rows: Vec<Row> = stmt
        .query_map([], |r| {
            Ok(Row {
                id: r.get(0)?,
                title: r.get(1)?,
                artist: r.get(2)?,
                genre: r.get(3)?,
                year: r.get(4)?,
                file_name: r.get(5)?,
                rel: r.get(6)?,
            })
        })?
        .collect::<std::result::Result<_, _>>()?;

    // Most common spelling per folded artist / genre.
    let mut artist_forms: HashMap<String, HashMap<String, i64>> = HashMap::new();
    let mut genre_forms: HashMap<String, HashMap<String, i64>> = HashMap::new();
    for r in &rows {
        if let Some(a) = &r.artist {
            *artist_forms
                .entry(
                    fold(a.trim())
                        .split_whitespace()
                        .collect::<Vec<_>>()
                        .join(" "),
                )
                .or_default()
                .entry(a.trim().to_string())
                .or_default() += 1;
        }
        if let Some(g) = &r.genre {
            let k: String = fold(g).chars().filter(|c| c.is_alphanumeric()).collect();
            *genre_forms
                .entry(k)
                .or_default()
                .entry(g.trim().to_string())
                .or_default() += 1;
        }
    }
    let best = |m: &HashMap<String, i64>| -> Option<(String, i64)> {
        m.iter()
            .max_by_key(|(k, v)| (**v, k.len() as i64))
            .map(|(k, v)| (k.clone(), *v))
    };

    for r in &rows {
        let stem = r
            .file_name
            .rsplit_once('.')
            .map(|x| x.0)
            .unwrap_or(&r.file_name);
        let parsed = parse_filename(stem);
        if let Some((a, t)) = &parsed {
            if r.artist.is_none() {
                insert(
                    conn,
                    r.id,
                    "artist",
                    None,
                    a,
                    "File name",
                    &format!("Parsed from the file name \"{}\".", r.file_name),
                    0.6,
                )?;
            }
            if r.title.is_none() {
                insert(
                    conn,
                    r.id,
                    "title",
                    None,
                    t,
                    "File name",
                    &format!("Parsed from the file name \"{}\".", r.file_name),
                    0.6,
                )?;
            }
        } else if r.title.is_none() {
            insert(
                conn,
                r.id,
                "title",
                None,
                strip_track_number(stem).trim(),
                "File name",
                "Taken from the file name.",
                0.4,
            )?;
        }
        if r.year.is_none() {
            if let Some(y) = year_in(&r.file_name).or_else(|| year_in(&r.rel)) {
                insert(
                    conn,
                    r.id,
                    "year",
                    None,
                    &y.to_string(),
                    "File name",
                    "A year in brackets appears in the file or folder name.",
                    0.45,
                )?;
            }
        }
        if r.genre.is_none() {
            let folders: Vec<&str> = r.rel.split(['/', '\\']).collect();
            for f in folders.iter().rev().skip(1) {
                let ff = fold(f.trim());
                if KNOWN_GENRES.contains(&ff.as_str()) {
                    insert(
                        conn,
                        r.id,
                        "genre",
                        None,
                        f.trim(),
                        "Folder name",
                        &format!("The file is in a folder called \"{}\".", f.trim()),
                        0.4,
                    )?;
                    break;
                }
            }
        }
        if let Some(a) = &r.artist {
            let k = fold(a.trim())
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ");
            if let Some((b, n)) = artist_forms.get(&k).and_then(best) {
                if b != a.trim() && n >= 2 {
                    insert(
                        conn,
                        r.id,
                        "artist",
                        Some(a),
                        &b,
                        "Library consistency",
                        &format!("\"{b}\" is how this artist is written on {n} other tracks."),
                        0.55,
                    )?;
                }
            }
        }
        if let Some(g) = &r.genre {
            let k: String = fold(g).chars().filter(|c| c.is_alphanumeric()).collect();
            if let Some((b, n)) = genre_forms.get(&k).and_then(best) {
                if b != g.trim() && n >= 2 {
                    insert(
                        conn,
                        r.id,
                        "genre",
                        Some(g),
                        &b,
                        "Library consistency",
                        &format!("\"{b}\" is the spelling used on {n} other tracks."),
                        0.5,
                    )?;
                }
            }
        }
    }
    let after: i64 = conn.query_row("SELECT COUNT(*) FROM suggestions", [], |r| r.get(0))?;
    Ok((after - before).max(0) as usize)
}

fn year_of(date: &Option<String>) -> Option<i64> {
    date.as_deref()
        .and_then(|d| d.get(..4))
        .and_then(|y| y.parse().ok())
        .filter(|y: &i64| (1000..=9999).contains(y))
}

/// Pick the MusicBrainz result that best matches and record suggestions.
pub fn apply_musicbrainz(conn: &Connection, track_id: i64, recs: &[MbRecording]) -> Result<usize> {
    let (title, artist, album, genre, year, orig, dur): (Option<String>, Option<String>, Option<String>, Option<String>, Option<i64>, Option<i64>, Option<i64>) = conn.query_row(
        "SELECT COALESCE(u.title,t.title), COALESCE(u.artist,t.artist), COALESCE(u.album,t.album), COALESCE(u.genre,t.genre), COALESCE(u.year,t.year), COALESCE(u.original_year,t.original_year), t.duration_ms
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
        params![track_id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?)),
    )?;
    let want_t = title.as_deref().map(base_title).unwrap_or_default();
    let want_a = artist.as_deref().map(base_artist).unwrap_or_default();
    let mut n = 0;
    for r in recs.iter().filter(|r| r.score >= 80.0).take(3) {
        let same_work = base_title(&r.title) == want_t && base_artist(&r.artist) == want_a;
        let dur_note = match (dur, r.length_ms) {
            (Some(a), Some(b)) => {
                let d = (a - b).abs() / 1000;
                if d > 15 {
                    format!(" Length differs by {d} s, so this may be a different version.")
                } else {
                    format!(" Length matches within {d} s.")
                }
            }
            _ => String::new(),
        };
        let ev = |what: &str| {
            format!(
                "MusicBrainz recording \"{}\" by {}{} (search score {:.0}). {what}{dur_note}",
                r.title,
                r.artist,
                r.disambiguation
                    .as_deref()
                    .map(|d| format!(" [{d}]"))
                    .unwrap_or_default(),
                r.score
            )
        };
        let conf = (r.score / 100.0) * if same_work { 0.9 } else { 0.6 };
        if let Some(y) = year_of(&r.first_release_date) {
            insert(conn, track_id, "original_year", orig.map(|v| v.to_string()).as_deref(), &y.to_string(), "MusicBrainz", &ev("Earliest release date of this recording (original release year, not a reissue or remix year)."), conf)?;
            n += 1;
            if year.is_none() {
                insert(
                    conn,
                    track_id,
                    "year",
                    None,
                    &y.to_string(),
                    "MusicBrainz",
                    &ev("Your file has no year; this is the earliest release year."),
                    conf * 0.9,
                )?;
            }
        }
        if !same_work || title.is_none() {
            insert(
                conn,
                track_id,
                "title",
                title.as_deref(),
                &r.title,
                "MusicBrainz",
                &ev("Title as listed on MusicBrainz."),
                conf,
            )?;
            insert(
                conn,
                track_id,
                "artist",
                artist.as_deref(),
                &r.artist,
                "MusicBrainz",
                &ev("Artist credit as listed on MusicBrainz."),
                conf,
            )?;
            n += 2;
        }
        if let Some(rt) = &r.release_title {
            if album.is_none() {
                insert(
                    conn,
                    track_id,
                    "album",
                    None,
                    rt,
                    "MusicBrainz",
                    &ev("Release this recording appears on."),
                    conf * 0.8,
                )?;
                n += 1;
            }
        }
        if let Some(l) = &r.label {
            insert(
                conn,
                track_id,
                "record_label",
                None,
                l,
                "MusicBrainz",
                &ev("Label of that release."),
                conf * 0.8,
            )?;
            n += 1;
        }
        if genre.is_none() {
            if let Some(g) = r.tags.first() {
                insert(
                    conn,
                    track_id,
                    "genre",
                    None,
                    g,
                    "MusicBrainz",
                    &ev("Most-used community tag for this recording."),
                    conf * 0.6,
                )?;
                n += 1;
            }
        }
    }
    Ok(n)
}

pub fn service_enabled(conn: &Connection, svc: &str) -> Result<bool> {
    Ok(crate::db::get_setting(conn, &format!("svc_{svc}"))?
        .map(|v| v == "1")
        .unwrap_or(false))
}

pub fn require_service(conn: &Connection, svc: &str) -> Result<()> {
    if !service_enabled(conn, svc)? {
        return invalid(format!(
            "{svc} is turned off. Turn it on in Settings → Online services first."
        ));
    }
    Ok(())
}

/// Look up tracks on MusicBrainz (rate-limited to one request per second).
pub fn musicbrainz_lookup(
    conn: &Connection,
    online: &dyn Online,
    ids: &[i64],
    ctl: &crate::scanner::ScanControl,
    p: &crate::jobs::Progress,
) -> Result<()> {
    require_service(conn, "musicbrainz")?;
    crate::jobs::set_total(p, ids.len() as u64);
    for id in ids {
        if crate::jobs::wait_or_cancelled(ctl) {
            break;
        }
        let (a, t): (Option<String>, Option<String>) = conn.query_row(
            "SELECT COALESCE(u.artist,t.artist), COALESCE(u.title,t.title) FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
            params![id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let (Some(a), Some(t)) = (a, t) else {
            crate::jobs::tick(p, false);
            continue;
        };
        let started = std::time::Instant::now();
        match online.musicbrainz_recordings(&a, &t) {
            Ok(recs) => {
                apply_musicbrainz(conn, *id, &recs)?;
                crate::jobs::tick(p, true);
            }
            Err(e) => {
                crate::jobs::message(p, e);
                crate::jobs::tick(p, false);
            }
        }
        let el = started.elapsed();
        if el < std::time::Duration::from_millis(1100) {
            std::thread::sleep(std::time::Duration::from_millis(1100) - el);
        }
    }
    Ok(())
}

/// The catalogue BPM for this file, corrected for the half/double-time confusion
/// that BPM detectors (and catalogues) make, and whether the audio analysis agrees.
/// Returns (bpm to suggest, agrees with the analysis).
pub fn catalog_bpm(catalog: f64, analysed: Option<f64>) -> Option<(f64, bool)> {
    if !(40.0..=250.0).contains(&catalog) {
        return None;
    }
    let tidy = |b: f64| {
        let r = b.round();
        if (b - r).abs() < 0.15 {
            r
        } else {
            (b * 100.0).round() / 100.0
        }
    };
    let Some(a) = analysed.filter(|a| *a > 0.0) else {
        return Some((tidy(catalog), false));
    };
    for f in [1.0, 2.0, 0.5] {
        let c = catalog * f;
        if (c - a).abs() / a <= 0.03 {
            // the audio says this tempo: take the catalogue's exact figure at the audio's octave
            return Some((tidy(c), true));
        }
    }
    Some((tidy(catalog), false))
}

fn norm_genre(g: &str) -> String {
    g.trim()
        .to_ascii_lowercase()
        .replace(['-', '/', '&'], " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// Is at least one online music catalogue switched on (and keyed, where it needs a key)?
pub fn catalog_sources_on(conn: &Connection, secrets: &dyn Secrets) -> Result<bool> {
    Ok(service_enabled(conn, "catalogs")?
        || (service_enabled(conn, "spotify")? && secrets.get("spotify").is_some())
        || (service_enabled(conn, "getsongbpm")? && secrets.get("getsongbpm").is_some())
        || (service_enabled(conn, "youtube")? && secrets.get("youtube").is_some()))
}

/// Spotify-style pitch class (0 = C) and mode (1 = major) as a key name.
pub fn pitch_class_key(key: i64, mode: i64) -> Option<String> {
    const N: [&str; 12] = [
        "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
    ];
    let n = N.get(usize::try_from(key).ok()?)?;
    Some(format!("{n}{}", if mode == 1 { "" } else { "m" }))
}

fn camelot(k: &str) -> Option<String> {
    crate::analysis::normalize_key(k).filter(|c| crate::analysis::parse_camelot(c).is_some())
}

/// Joins source names for evidence: "Deezer, Spotify and Apple Music".
fn names(v: &[&str]) -> String {
    match v {
        [] => String::new(),
        [a] => a.to_string(),
        _ => format!("{} and {}", v[..v.len() - 1].join(", "), v[v.len() - 1]),
    }
}

/// Record suggestions from catalogue matches of the same recording (same title and
/// artist, length within 10 s, closest first). Values that several sources agree on
/// (or that the audio analysis confirms) get high confidence, so auto-prep corrects
/// them; one source alone only fills empty fields; genres, artists and albums the DJ
/// already has are only ever suggested.
pub fn apply_catalog(conn: &Connection, track_id: i64, found: &[CatalogMatch]) -> Result<usize> {
    #[allow(clippy::type_complexity)]
    let (title, artist, album, genre, year, bpm, analysed, label, dur, key, a_key): (Option<String>, Option<String>, Option<String>, Option<String>, Option<i64>, Option<f64>, Option<f64>, Option<String>, Option<i64>, Option<String>, Option<String>) = conn.query_row(
        "SELECT COALESCE(u.title,t.title), COALESCE(u.artist,t.artist), COALESCE(u.album,t.album), COALESCE(u.genre,t.genre), COALESCE(u.year,t.year),
                COALESCE(u.bpm,t.bpm_tag,a.bpm), a.bpm, COALESCE(u.record_label,t.label), t.duration_ms,
                keynorm(COALESCE(u.musical_key,t.key_tag,a.camelot)), a.camelot
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id LEFT JOIN analysis a ON a.track_id=t.id WHERE t.id=?1",
        params![track_id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?, r.get(7)?, r.get(8)?, r.get(9)?, r.get(10)?)),
    )?;
    let (Some(title), Some(artist)) = (title, artist) else {
        return Ok(0);
    };
    let (want_t, want_a) = (base_title(&title), base_artist(&artist));
    let mut found: Vec<&CatalogMatch> = found.iter().collect();
    found.sort_by_key(|m| match (dur, m.duration_ms) {
        (Some(a), Some(b)) => (a - b).abs(),
        _ => i64::MAX / 2,
    });
    // Best match per source: the same recording, and the same length when known.
    let mut best: Vec<(&CatalogMatch, f64)> = vec![];
    for m in found {
        if base_title(&m.title) != want_t || base_artist(&m.artist) != want_a {
            continue;
        }
        let fit = match (dur, m.duration_ms) {
            (Some(a), Some(b)) if (a - b).abs() > 10_000 => continue, // another version
            (Some(a), Some(b)) if (a - b).abs() <= 3_000 => 1.0,
            (Some(_), Some(_)) => 0.92,
            _ => 0.85,
        };
        if !best.iter().any(|(b, _)| b.source == m.source) {
            best.push((m, fit));
        }
    }
    if best.is_empty() {
        return Ok(0);
    }
    let fit = best.iter().map(|(_, f)| *f).fold(0.0, f64::max);
    let mut n = 0;

    // BPM: every source's tempo, checked against the audio analysis.
    let bpms: Vec<(f64, bool, &str, f64)> = best
        .iter()
        .filter_map(|(m, f)| {
            m.bpm
                .and_then(|b| catalog_bpm(b, analysed))
                .map(|(v, ok)| (v, ok, m.source.as_str(), *f))
        })
        .collect();
    let confirmed: Vec<&(f64, bool, &str, f64)> = bpms.iter().filter(|b| b.1).collect();
    let pick = if let Some(c) = confirmed.first() {
        let srcs: Vec<&str> = confirmed.iter().map(|b| b.2).collect();
        Some((c.0, (if confirmed.len() >= 2 { 0.95 } else { 0.93 }) * c.3,
            format!("{} list{} {} BPM, and this file's audio analysis agrees ({:.1} BPM measured), so this is the exact tempo.",
                names(&srcs), if srcs.len() == 1 { "s" } else { "" }, c.0, analysed.unwrap_or(0.0)), names(&srcs)))
    } else if let Some(first) = bpms.first() {
        let agree: Vec<&str> = bpms
            .iter()
            .filter(|b| (b.0 - first.0).abs() / first.0 <= 0.01)
            .map(|b| b.2)
            .collect();
        let conf = match (analysed.is_some(), agree.len() >= 2) {
            (true, _) => 0.45, // the audio says otherwise: review by ear
            (false, true) => 0.88,
            (false, false) => 0.7,
        } * first.3;
        let ev = match analysed {
            Some(a) => format!("{} list{} {} BPM, but the audio analysis measured {a:.1} BPM. Check by ear before accepting.", names(&agree), if agree.len() == 1 { "s" } else { "" }, first.0),
            None => format!("{} list{} {} BPM. The file hasn't been analysed yet.", names(&agree), if agree.len() == 1 { "s" } else { "" }, first.0),
        };
        Some((first.0, conf, ev, names(&agree)))
    } else {
        None
    };
    if let Some((value, conf, ev, src)) = pick {
        if bpm.is_none_or(|b| (b - value).abs() > 0.4) {
            insert(
                conn,
                track_id,
                "bpm",
                bpm.map(|b| format!("{b}")).as_deref(),
                &format!("{value}"),
                &src,
                &ev,
                conf,
            )?;
            n += 1;
        }
    }

    // Musical key (GetSongBPM, some Spotify apps): checked against the audio analysis.
    let keys: Vec<(String, &str, f64)> = best
        .iter()
        .filter_map(|(m, f)| {
            m.key
                .as_deref()
                .and_then(camelot)
                .map(|k| (k, m.source.as_str(), *f))
        })
        .collect();
    if let Some((k, _, f)) = keys.first() {
        let srcs: Vec<&str> = keys.iter().filter(|x| &x.0 == k).map(|x| x.1).collect();
        let audio = a_key.as_deref().and_then(camelot);
        let (conf, ev) = match audio.as_deref() {
            Some(a) if a == k => (0.93, format!("{} list{} the key as {k}, and this file's audio analysis agrees.", names(&srcs), if srcs.len() == 1 { "s" } else { "" })),
            Some(a) => (0.5, format!("{} list{} the key as {k}, but the audio analysis found {a}. Check by ear before accepting.", names(&srcs), if srcs.len() == 1 { "s" } else { "" })),
            None if srcs.len() >= 2 => (0.86, format!("{} agree the key is {k}.", names(&srcs))),
            None => (0.65, format!("{} lists the key as {k}.", srcs[0])),
        };
        if key.as_deref() != Some(k.as_str()) {
            insert(
                conn,
                track_id,
                "key",
                key.as_deref(),
                k,
                &names(&srcs),
                &ev,
                conf * f,
            )?;
            n += 1;
        }
    }

    // Release year: the earliest any source lists (reissues and compilations are later).
    let years: Vec<(i64, &str)> = best
        .iter()
        .filter_map(|(m, _)| year_of(&m.release_date).map(|y| (y, m.source.as_str())))
        .collect();
    if let Some(&(y, _)) = years.iter().min_by_key(|(y, _)| *y) {
        let srcs: Vec<&str> = years
            .iter()
            .filter(|(v, _)| *v == y)
            .map(|(_, s)| *s)
            .collect();
        let agree = srcs.len() >= 2;
        if year != Some(y) {
            let ev = if agree {
                format!(
                    "{} {} list this recording as released in {y}.",
                    names(&srcs),
                    if srcs.len() == 2 { "both" } else { "all" }
                )
            } else {
                format!("{} lists this recording as released in {y}; other sources may differ (reissues and compilations show later years).", srcs[0])
            };
            let conf = if agree { 0.9 } else { 0.62 } * fit;
            let src = if agree {
                srcs.join(" + ")
            } else {
                srcs[0].to_string()
            };
            insert(
                conn,
                track_id,
                "year",
                year.map(|v| v.to_string()).as_deref(),
                &y.to_string(),
                &src,
                &ev,
                conf,
            )?;
            n += 1;
        }
    }

    // Genre: Apple Music's is the most specific, then Spotify's (artist), then Deezer's
    // primary one. Agreement fills an empty genre confidently; an existing one is only suggested.
    let order = ["Apple Music", "Spotify", "Deezer", "GetSongBPM"];
    let mut genres: Vec<(&str, &str)> = vec![];
    for o in order {
        if let Some((m, _)) = best.iter().find(|(m, _)| m.source == o) {
            if let Some(g) = m.genres.first().filter(|g| {
                !g.trim().is_empty()
                    && !["music", "other", "unknown"].contains(&norm_genre(g).as_str())
            }) {
                genres.push((g.as_str(), o));
            }
        }
    }
    if let Some(&(g, _)) = genres.first() {
        let srcs: Vec<&str> = genres
            .iter()
            .filter(|(x, _)| norm_genre(x) == norm_genre(g))
            .map(|(_, s)| *s)
            .collect();
        let agree = srcs.len() >= 2;
        if genre
            .as_deref()
            .is_none_or(|cur| norm_genre(cur) != norm_genre(g))
        {
            let ev = if agree {
                format!("{} file this recording under {g}.", names(&srcs))
            } else {
                format!("{} files this recording under {g}.", srcs[0])
            };
            let conf = if genre.is_some() {
                0.7
            } else if agree {
                0.88
            } else {
                0.6
            } * fit;
            insert(
                conn,
                track_id,
                "genre",
                genre.as_deref(),
                g,
                &srcs.join(" + "),
                &ev,
                conf,
            )?;
            n += 1;
        }
    }

    // Artist credit and album: spelling/credit differences the sources agree on are suggested;
    // an empty album is filled.
    let credits: Vec<(&str, &str)> = best
        .iter()
        .map(|(m, _)| (m.artist.as_str(), m.source.as_str()))
        .collect();
    if let Some(&(c, _)) = credits.iter().find(|(c, _)| *c != artist) {
        let srcs: Vec<&str> = credits
            .iter()
            .filter(|(x, _)| *x == c)
            .map(|(_, s)| *s)
            .collect();
        if srcs.len() >= 2 {
            insert(
                conn,
                track_id,
                "artist",
                Some(&artist),
                c,
                &srcs.join(" + "),
                &format!("{} credit this recording to \"{c}\".", names(&srcs)),
                0.7 * fit,
            )?;
            n += 1;
        }
    }
    if album.is_none() {
        let albums: Vec<(&str, &str)> = best
            .iter()
            .filter_map(|(m, _)| m.album.as_deref().map(|a| (a, m.source.as_str())))
            .collect();
        if let Some(&(al, _)) = albums.first() {
            let srcs: Vec<&str> = albums
                .iter()
                .filter(|(x, _)| fold(x) == fold(al))
                .map(|(_, s)| *s)
                .collect();
            let conf = if srcs.len() >= 2 { 0.85 } else { 0.65 } * fit;
            insert(
                conn,
                track_id,
                "album",
                None,
                al,
                &srcs.join(" + "),
                &format!(
                    "{} list{} this recording on \"{al}\".",
                    names(&srcs),
                    if srcs.len() == 1 { "s" } else { "" }
                ),
                conf,
            )?;
            n += 1;
        }
    }

    // Record label: fills an empty field only.
    if label.is_none() {
        if let Some((m, f)) = best
            .iter()
            .find(|(m, _)| m.label.as_deref().is_some_and(|l| !l.trim().is_empty()))
        {
            let l = m.label.as_deref().unwrap_or_default();
            insert(
                conn,
                track_id,
                "record_label",
                None,
                l,
                m.source.as_str(),
                &format!("{} lists the label of this release as {l}.", m.source),
                0.7 * f,
            )?;
            n += 1;
        }
    }
    Ok(n)
}

/// Look tracks up in every switched-on catalogue (Deezer & Apple Music, Spotify,
/// GetSongBPM) and record suggestions.
pub fn catalog_lookup(
    conn: &Connection,
    online: &dyn Online,
    secrets: &dyn Secrets,
    ids: &[i64],
    ctl: &crate::scanner::ScanControl,
    p: &crate::jobs::Progress,
) -> Result<usize> {
    let free = service_enabled(conn, "catalogs")?;
    let spotify = service_enabled(conn, "spotify")?
        .then(|| secrets.get("spotify"))
        .flatten();
    let gsb = service_enabled(conn, "getsongbpm")?
        .then(|| secrets.get("getsongbpm"))
        .flatten();
    let mut yt = service_enabled(conn, "youtube")?
        .then(|| secrets.get("youtube"))
        .flatten();
    if !free && spotify.is_none() && gsb.is_none() && yt.is_none() {
        return invalid("Turn on Deezer & Apple Music, Spotify, GetSongBPM or YouTube in Settings → Online services first.");
    }
    crate::jobs::set_total(p, ids.len() as u64);
    let mut n = 0;
    for id in ids {
        if crate::jobs::wait_or_cancelled(ctl) {
            break;
        }
        let (a, t): (Option<String>, Option<String>) = conn.query_row(
            "SELECT COALESCE(u.artist,t.artist), COALESCE(u.title,t.title) FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
            params![id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let (Some(a), Some(t)) = (a, t) else {
            crate::jobs::tick(p, false);
            continue;
        };
        let mut all: Vec<CatalogMatch> = vec![];
        let mut errors: Vec<String> = vec![];
        let mut take = |r: std::result::Result<Vec<CatalogMatch>, String>| match r {
            Ok(v) => all.extend(v),
            Err(e) => errors.push(e),
        };
        if free {
            take(online.catalog_lookup(&a, &t));
        }
        if let Some(c) = &spotify {
            take(online.spotify_lookup(c, &a, &t));
        }
        if let Some(k) = &gsb {
            take(online.getsongbpm_lookup(k, &a, &t));
        }
        let had_yt = yt.is_some();
        if let Some(k) = yt.clone() {
            let r = online.youtube_lookup(&k, &a, &t);
            if r.as_ref().is_err_and(|e| e.contains("quota")) {
                // the free daily quota is used up: carry on without YouTube today
                crate::jobs::message(
                    p,
                    "YouTube's free daily quota is used up; continuing with the other sources.",
                );
                yt = None;
            }
            take(r);
        }
        let sources = usize::from(free)
            + usize::from(spotify.is_some())
            + usize::from(gsb.is_some())
            + usize::from(had_yt);
        if errors.len() == sources {
            crate::jobs::message(p, errors.join("; "));
            crate::jobs::tick(p, false);
            continue;
        }
        n += apply_catalog(conn, *id, &all)?;
        conn.execute(
            "INSERT INTO catalog_checked(track_id, checked_at) VALUES (?1, ?2)
             ON CONFLICT(track_id) DO UPDATE SET checked_at=excluded.checked_at",
            params![id, now_ms()],
        )?;
        crate::jobs::tick(p, true);
    }
    Ok(n)
}

/// Fingerprint lookup. The UI must have asked the DJ before calling this.
pub fn acoustid_lookup(
    conn: &Connection,
    online: &dyn Online,
    secrets: &dyn Secrets,
    ids: &[i64],
    ctl: &crate::scanner::ScanControl,
    p: &crate::jobs::Progress,
) -> Result<()> {
    require_service(conn, "acoustid")?;
    let key = secrets.get("acoustid").ok_or_else(|| {
        Error::Invalid("Add your AcoustID application key in Settings first.".into())
    })?;
    crate::jobs::set_total(p, ids.len() as u64);
    for id in ids {
        if crate::jobs::wait_or_cancelled(ctl) {
            break;
        }
        let fp: Option<(String, i64)> = conn
            .query_row("SELECT fingerprint_encoded, duration_ms FROM analysis WHERE track_id=?1 AND fingerprint_encoded IS NOT NULL", params![id], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        let Some((fp, dur)) = fp else {
            crate::jobs::message(p, "Some tracks have not been analysed yet; analyse them first to create a fingerprint.");
            crate::jobs::tick(p, false);
            continue;
        };
        let started = std::time::Instant::now();
        match online.acoustid_lookup(&key, (dur / 1000) as u32, &fp) {
            Ok(matches) => {
                let (title, artist): (Option<String>, Option<String>) =
                    conn.query_row("SELECT COALESCE(u.title,t.title), COALESCE(u.artist,t.artist) FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1", params![id], |r| Ok((r.get(0)?, r.get(1)?)))?;
                for m in matches.iter().filter(|m| m.score >= 0.5).take(2) {
                    let ev = format!(
                        "Audio fingerprint matched AcoustID recording {} with score {:.2}. A fingerprint match is a candidate, not proof of the exact version or release.",
                        m.recording_mbid, m.score
                    );
                    if let Some(t) = &m.title {
                        insert(
                            conn,
                            *id,
                            "title",
                            title.as_deref(),
                            t,
                            "AcoustID",
                            &ev,
                            m.score * 0.8,
                        )?;
                    }
                    if let Some(a) = &m.artist {
                        insert(
                            conn,
                            *id,
                            "artist",
                            artist.as_deref(),
                            a,
                            "AcoustID",
                            &ev,
                            m.score * 0.8,
                        )?;
                    }
                    if let Some(y) = m.first_year {
                        insert(
                            conn,
                            *id,
                            "original_year",
                            None,
                            &y.to_string(),
                            "AcoustID",
                            &ev,
                            m.score * 0.6,
                        )?;
                    }
                }
                crate::jobs::tick(p, true);
            }
            Err(e) => {
                crate::jobs::message(p, e);
                crate::jobs::tick(p, false);
            }
        }
        let el = started.elapsed();
        if el < std::time::Duration::from_millis(350) {
            std::thread::sleep(std::time::Duration::from_millis(350) - el);
        }
    }
    Ok(())
}

/// Accept the best pending suggestion per track and field at or above `min` confidence.
pub fn accept_bulk(conn: &Connection, min: f64, source: Option<&str>) -> Result<usize> {
    let list = list(conn, Some("pending"), None, 50_000)?;
    let mut n = 0;
    for s in list.iter().filter(|s| {
        s.confidence.unwrap_or(0.0) >= min && source.map(|x| x == s.source).unwrap_or(true)
    }) {
        let still: bool = conn.query_row(
            "SELECT status='pending' FROM suggestions WHERE id=?1",
            params![s.id],
            |r| r.get(0),
        )?;
        if still && accept(conn, s.id, None).is_ok() {
            n += 1;
        }
    }
    Ok(n)
}

/// The fields auto-prep may fill in the catalogue.
const AUTO_FIELDS: &[&str] = &[
    "bpm",
    "key",
    "title",
    "artist",
    "album",
    "genre",
    "year",
    "original_year",
    "record_label",
    "version_label",
];

/// Recommended fixes: fill empty fields from the best suggestion at or above
/// `min_fill`; replace an existing value only at or above `min_replace`.
/// Suggestions are taken best-first, so only the strongest one per track and
/// field is applied (the others are marked superseded by `accept`).
pub fn accept_recommended(conn: &Connection, min_fill: f64, min_replace: f64) -> Result<usize> {
    let list = list(conn, Some("pending"), None, 50_000)?;
    let mut n = 0;
    for s in list
        .iter()
        .filter(|s| AUTO_FIELDS.contains(&s.field.as_str()))
    {
        let c = s.confidence.unwrap_or(0.0);
        let empty = s
            .current_value
            .as_deref()
            .map(|v| v.trim().is_empty())
            .unwrap_or(true);
        if c < if empty { min_fill } else { min_replace } {
            continue;
        }
        let still: bool = conn.query_row(
            "SELECT status='pending' FROM suggestions WHERE id=?1",
            params![s.id],
            |r| r.get(0),
        )?;
        if still && accept(conn, s.id, None).is_ok() {
            n += 1;
        }
    }
    Ok(n)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn spotify_pitch_classes_become_keys() {
        assert_eq!(pitch_class_key(9, 0).as_deref(), Some("Am"));
        assert_eq!(pitch_class_key(0, 1).as_deref(), Some("C"));
        assert_eq!(pitch_class_key(-1, 1), None); // Spotify's "no key detected"
        assert_eq!(camelot("Am").as_deref(), Some("8A"));
        assert_eq!(camelot("F♯m").as_deref(), Some("11A"));
        assert_eq!(camelot("1m").as_deref(), Some("8A")); // Open Key 1m = A minor
    }
    #[test]
    fn catalogue_bpm_is_checked_against_the_audio() {
        // agrees: the catalogue's exact figure is used
        assert_eq!(catalog_bpm(124.0, Some(123.7)), Some((124.0, true)));
        // the analysis found half time: the catalogue tempo at the audio's octave is kept
        assert_eq!(catalog_bpm(128.0, Some(64.1)), Some((64.0, true)));
        // and double time
        assert_eq!(catalog_bpm(87.0, Some(174.2)), Some((174.0, true)));
        // disagreement is flagged, not trusted
        assert_eq!(catalog_bpm(140.0, Some(124.0)), Some((140.0, false)));
        assert_eq!(catalog_bpm(122.46, None), Some((122.46, false)));
        assert_eq!(catalog_bpm(0.0, Some(120.0)), None);
    }
    #[test]
    fn parses_file_names() {
        assert_eq!(
            parse_filename("01 - Wizkid - Essence"),
            Some(("Wizkid".into(), "Essence".into()))
        );
        assert_eq!(
            parse_filename("03. Rema - Calm Down (Extended)"),
            Some(("Rema".into(), "Calm Down (Extended)".into()))
        );
        assert_eq!(
            parse_filename("Fik_Fameica - Darling"),
            Some(("Fik Fameica".into(), "Darling".into()))
        );
        assert_eq!(parse_filename("untagged recording"), None);
        assert_eq!(year_in("Darling (2019).mp3"), Some(2019));
        assert_eq!(year_in("Darling 2019.mp3"), None);
    }
}
