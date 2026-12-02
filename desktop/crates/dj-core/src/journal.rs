//! Operation journal for every approved file change (tag writes, renames,
//! moves, removals to the holding area). A row is written *before* the file
//! system is touched and advanced after each step, so a crash or power cut
//! leaves an honest record: `db::mark_interrupted` turns unfinished rows into
//! `interrupted` at the next start, and Recovery shows what is on disk now.
use crate::db::now_ms;
use crate::error::{invalid, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::path::Path;

pub fn begin(conn: &Connection, batch: &str, kind: &str, track_id: Option<i64>, src: &str, dst: Option<&str>, before_hash: Option<&str>) -> Result<i64> {
    let t = now_ms();
    conn.execute(
        "INSERT INTO op_journal(batch, kind, track_id, src_path, dst_path, before_hash, state, created_at, updated_at) VALUES (?1,?2,?3,?4,?5,?6,'planned',?7,?7)",
        params![batch, kind, track_id, src, dst, before_hash, t],
    )?;
    Ok(conn.last_insert_rowid())
}

pub fn set_backup(conn: &Connection, id: i64, backup: &str) -> Result<()> {
    conn.execute("UPDATE op_journal SET backup_path=?2, updated_at=?3 WHERE id=?1", params![id, backup, now_ms()])?;
    Ok(())
}

/// Advance a row. `after_hash`/`detail` are kept when None.
pub fn mark(conn: &Connection, id: i64, state: &str, after_hash: Option<&str>, detail: Option<&str>) -> Result<()> {
    conn.execute(
        "UPDATE op_journal SET state=?2, after_hash=COALESCE(?3, after_hash), detail=COALESCE(?4, detail), updated_at=?5 WHERE id=?1",
        params![id, state, after_hash, detail, now_ms()],
    )?;
    Ok(())
}

pub fn summary(conn: &Connection) -> Result<Value> {
    let n = |sql: &str| -> Result<i64> { Ok(conn.query_row(sql, [], |r| r.get(0))?) };
    Ok(json!({
        "interrupted": n("SELECT COUNT(*) FROM op_journal WHERE state='interrupted'")?,
        "failed": n("SELECT COUNT(*) FROM op_journal WHERE state='failed' AND created_at > (strftime('%s','now')-30*86400)*1000")?,
        "holding": n("SELECT COUNT(*) FROM file_ops WHERE op='remove' AND status='done'")?,
    }))
}

fn exists(p: Option<&str>) -> Option<bool> {
    p.map(|p| Path::new(p).exists())
}

/// Journal rows (newest first), each with what is on disk right now so the DJ
/// can judge an interrupted step: does the original still exist, did the new
/// file appear, is the backup there, does the file still match its old hash.
pub fn list(conn: &Connection, only_open: bool, limit: i64) -> Result<Vec<Value>> {
    let mut st = conn.prepare(
        "SELECT id, batch, kind, track_id, src_path, dst_path, backup_path, before_hash, after_hash, state, detail, created_at, updated_at \
         FROM op_journal WHERE (?1=0 OR state='interrupted' OR (state='failed' AND COALESCE(detail,'') NOT LIKE '%[reviewed]%')) ORDER BY id DESC LIMIT ?2",
    )?;
    let rows = st.query_map(params![only_open as i64, limit.clamp(1, 2000)], |r| {
        Ok((
            r.get::<_, i64>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?, r.get::<_, Option<i64>>(3)?,
            r.get::<_, Option<String>>(4)?, r.get::<_, Option<String>>(5)?, r.get::<_, Option<String>>(6)?,
            r.get::<_, Option<String>>(7)?, r.get::<_, Option<String>>(8)?, r.get::<_, String>(9)?,
            r.get::<_, Option<String>>(10)?, r.get::<_, i64>(11)?, r.get::<_, i64>(12)?,
        ))
    })?;
    let mut out = vec![];
    for row in rows {
        let (id, batch, kind, track_id, src, dst, backup, before, after, state, detail, created, updated) = row?;
        // Only hash on demand for interrupted tag writes (one file, bounded).
        let src_matches_before = if state == "interrupted" && kind == "tag_write" {
            match (&src, &before) {
                (Some(s), Some(b)) if Path::new(s).is_file() => crate::scanner::hash_file(Path::new(s), None).ok().flatten().map(|h| &h == b),
                _ => None,
            }
        } else {
            None
        };
        let advice = advice(&kind, &state, exists(src.as_deref()), exists(dst.as_deref()), exists(backup.as_deref()), src_matches_before);
        out.push(json!({
            "id": id, "batch": batch, "kind": kind, "track_id": track_id, "src_path": src, "dst_path": dst,
            "backup_path": backup, "before_hash": before, "after_hash": after, "state": state, "detail": detail,
            "created_at": created, "updated_at": updated,
            "src_exists": exists(src.as_deref()), "dst_exists": exists(dst.as_deref()), "backup_exists": exists(backup.as_deref()),
            "src_matches_before": src_matches_before, "advice": advice,
        }));
    }
    Ok(out)
}

/// Plain-language reading of an interrupted or failed step.
pub fn advice(kind: &str, state: &str, src: Option<bool>, dst: Option<bool>, backup: Option<bool>, unchanged: Option<bool>) -> String {
    if state == "failed" {
        return "This step failed and was stopped before changing anything that couldn't be put back. See the detail.".into();
    }
    if state != "interrupted" {
        return String::new();
    }
    match kind {
        "tag_write" => match (unchanged, backup) {
            (Some(true), _) => "The file is exactly as it was before. Nothing was changed; you can dismiss this.".into(),
            (Some(false), Some(true)) => "The file differs from before and a verified backup exists. Restore the backup if the file doesn't play or look right.".into(),
            (Some(false), _) => "The file differs from before and no backup was found. Check it in your DJ software.".into(),
            _ => "The file is not at its path (drive offline or moved). Reconnect it and check again.".into(),
        },
        _ => match (src, dst) {
            (Some(true), Some(false)) | (Some(true), None) => "The original is still in place and nothing was moved. You can dismiss this.".into(),
            (Some(false), Some(true)) => "The file reached its new location. DJ Assistant may still list the old path; rescan the folder to update it.".into(),
            (Some(true), Some(true)) => "Both the original and a copy exist (an interrupted copy between drives). Compare them, then remove the extra copy safely from Files.".into(),
            _ => "Neither location is reachable right now (drive offline?). Reconnect and check again.".into(),
        },
    }
}

/// Mark an interrupted/failed row as reviewed by the DJ.
pub fn dismiss(conn: &Connection, id: i64) -> Result<()> {
    let state: Option<String> = conn.query_row("SELECT state FROM op_journal WHERE id=?1", params![id], |r| r.get(0)).optional()?;
    match state.as_deref() {
        Some("interrupted") | Some("failed") => {
            conn.execute(
                "UPDATE op_journal SET state='failed', detail=COALESCE(detail,'') || ' [reviewed]', updated_at=?2 WHERE id=?1",
                params![id, now_ms()],
            )?;
            Ok(())
        }
        Some(_) => invalid("only interrupted or failed steps can be dismissed"),
        None => invalid("no such step"),
    }
}

/// Restore the verified backup over an interrupted tag write. Only when the
/// backup still matches the hash recorded before the write, and the file at
/// the path is not already identical to it.
pub fn restore_backup(conn: &Connection, id: i64) -> Result<()> {
    let (kind, state, src, backup, before): (String, String, Option<String>, Option<String>, Option<String>) = conn.query_row(
        "SELECT kind, state, src_path, backup_path, before_hash FROM op_journal WHERE id=?1",
        params![id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
    )?;
    if kind != "tag_write" || state != "interrupted" {
        return invalid("only interrupted tag writes can be restored here");
    }
    let (Some(src), Some(backup), Some(before)) = (src, backup, before) else {
        return invalid("no backup was recorded for this step");
    };
    let (src, backup) = (Path::new(&src), Path::new(&backup));
    if crate::scanner::hash_file(backup, None)?.as_deref() != Some(before.as_str()) {
        return invalid("the backup no longer matches the original; nothing was changed");
    }
    if src.is_file() && crate::scanner::hash_file(src, None)?.as_deref() == Some(before.as_str()) {
        mark(conn, id, "rolled_back", None, Some("file already matched the original"))?;
        return Ok(());
    }
    // Copy to a sibling temp, verify, then replace.
    let tmp = src.with_file_name(format!(".{}.djassistant-restore.tmp", src.file_name().map(|n| n.to_string_lossy()).unwrap_or_default()));
    std::fs::copy(backup, &tmp)?;
    if crate::scanner::hash_file(&tmp, None)?.as_deref() != Some(before.as_str()) {
        let _ = std::fs::remove_file(&tmp);
        return invalid("the restored copy didn't verify; nothing was changed");
    }
    if let Err(e) = std::fs::rename(&tmp, src) {
        let _ = std::fs::remove_file(&tmp);
        return invalid(format!("couldn't replace the file (open in another app?): {e}"));
    }
    mark(conn, id, "rolled_back", Some(&before), Some("restored from the verified backup"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interrupted_rows_are_marked_only_at_app_open() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("c.sqlite3");
        let c = crate::db::open(&db).unwrap();
        let id = begin(&c, "b1", "move", None, "/nope/a.mp3", Some("/nope/b.mp3"), None).unwrap();
        mark(&c, id, "started", None, None).unwrap();
        // A background job opening its own connection must not touch it.
        let other = crate::db::open(&db).unwrap();
        let s: String = other.query_row("SELECT state FROM op_journal WHERE id=?1", [id], |r| r.get(0)).unwrap();
        assert_eq!(s, "started");
        crate::db::mark_interrupted(&other).unwrap();
        let rows = list(&other, true, 10).unwrap();
        assert_eq!(rows[0]["state"], "interrupted");
        assert!(rows[0]["advice"].as_str().unwrap().contains("Neither location"));
        assert_eq!(summary(&other).unwrap()["interrupted"], 1);
        dismiss(&other, id).unwrap();
        assert_eq!(summary(&other).unwrap()["interrupted"], 0);
    }

    #[test]
    fn restore_backup_verifies_before_replacing() {
        let dir = tempfile::tempdir().unwrap();
        let c = crate::db::open(&dir.path().join("c.sqlite3")).unwrap();
        let f = dir.path().join("t.mp3");
        let b = dir.path().join("t.bak");
        std::fs::write(&f, b"original").unwrap();
        std::fs::copy(&f, &b).unwrap();
        let before = crate::scanner::hash_file(&f, None).unwrap().unwrap();
        let id = begin(&c, "b", "tag_write", None, &f.to_string_lossy(), None, Some(&before)).unwrap();
        set_backup(&c, id, &b.to_string_lossy()).unwrap();
        mark(&c, id, "started", None, None).unwrap();
        std::fs::write(&f, b"half-written").unwrap();
        crate::db::mark_interrupted(&c).unwrap();
        let row = &list(&c, true, 5).unwrap()[0];
        assert_eq!(row["src_matches_before"], false);
        restore_backup(&c, id).unwrap();
        assert_eq!(std::fs::read(&f).unwrap(), b"original");
        // A tampered backup is refused.
        let id2 = begin(&c, "b", "tag_write", None, &f.to_string_lossy(), None, Some(&before)).unwrap();
        set_backup(&c, id2, &b.to_string_lossy()).unwrap();
        std::fs::write(&b, b"tampered").unwrap();
        crate::db::mark_interrupted(&c).unwrap();
        assert!(restore_backup(&c, id2).is_err());
    }
}
