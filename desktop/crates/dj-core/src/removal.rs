//! Removing songs from the library, as in 2.x (`removal.dart`): the song
//! leaves the catalogue (with its crates, tags, ratings and analysis) and its
//! path is remembered, so later scans skip the file. The music file itself is
//! not touched. Hidden songs can be brought back: they return on the next
//! scan.
use crate::db::now_ms;
use crate::error::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

pub fn remove_from_library(conn: &Connection, ids: &[i64]) -> Result<usize> {
    let tx = conn.unchecked_transaction()?;
    let mut n = 0;
    for id in ids {
        let r: Option<(String, String, Option<String>, Option<String>)> = tx
            .query_row(
                "SELECT t.path, t.path_key, COALESCE(u.artist,t.artist), COALESCE(u.title,t.title,t.file_name) FROM tracks t \
                 LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?;
        let Some((path, key, artist, title)) = r else { continue };
        tx.execute(
            "INSERT OR REPLACE INTO hidden_tracks(path_key, path, artist, title, hidden_at) VALUES (?1,?2,?3,?4,?5)",
            params![key, path, artist, title, now_ms()],
        )?;
        tx.execute("DELETE FROM tracks WHERE id=?1", [id])?;
        n += 1;
    }
    tx.commit()?;
    Ok(n)
}

/// Songs removed from the library, newest first.
pub fn hidden(conn: &Connection, limit: i64) -> Result<Vec<Value>> {
    let mut st = conn.prepare("SELECT path_key, path, artist, title, hidden_at FROM hidden_tracks ORDER BY hidden_at DESC LIMIT ?1")?;
    let v = st
        .query_map([limit], |r| {
            Ok(json!({"path_key": r.get::<_, String>(0)?, "path": r.get::<_, String>(1)?, "artist": r.get::<_, Option<String>>(2)?,
                "title": r.get::<_, Option<String>>(3)?, "hidden_at": r.get::<_, i64>(4)?}))
        })?
        .collect::<std::result::Result<_, _>>()?;
    Ok(v)
}

/// Lets these songs back in; they return on the next scan.
pub fn restore(conn: &Connection, keys: &[String]) -> Result<usize> {
    let mut n = 0;
    for k in keys {
        n += conn.execute("DELETE FROM hidden_tracks WHERE path_key=?1", [k])?;
    }
    Ok(n)
}
