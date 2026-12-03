//! Library migration: copy a music folder to a new drive or folder, verify
//! every file, then (as a separate, approved step) switch the catalogue over
//! so every track, crate, edit and analysis follows.
//!
//! * The copy never overwrites anything and never deletes the originals. When
//!   you're happy, you delete the old copy yourself.
//! * Switching changes the catalogue only, keeps track ids, and can be
//!   switched back while the old folder still exists.
//! * Serato keeps its own paths. After switching, Serato crates can be
//!   written for the new location with the Serato export (new files only);
//!   that step has not been tested on real Serato installs yet.
use crate::db::now_ms;
use crate::error::{invalid, Error, Result};
use crate::jobs::{lock, Progress};
use crate::paths;
use crate::scanner::ScanControl;
use crate::vcopy;
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

#[derive(Debug, Clone, Serialize)]
pub struct Plan {
    pub root_id: i64,
    pub from: String,
    pub to: String,
    pub files: u64,
    pub bytes: u64,
    pub tracks: i64,
    pub free_bytes: Option<u64>,
    pub enough_space: bool,
}

fn root(conn: &Connection, id: i64) -> Result<(String, String)> {
    conn.query_row(
        "SELECT path, status FROM library_roots WHERE id=?1",
        params![id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
    .optional()?
    .ok_or_else(|| Error::NotFound("music folder".into()))
}

fn files(dir: &Path) -> Vec<(PathBuf, PathBuf, u64)> {
    walkdir::WalkDir::new(dir)
        .follow_links(false)
        .into_iter()
        .filter_map(|e| e.ok())
        .filter(|e| e.file_type().is_file())
        .filter_map(|e| {
            let rel = e.path().strip_prefix(dir).ok()?.to_path_buf();
            Some((
                e.path().to_path_buf(),
                rel,
                e.metadata().map(|m| m.len()).unwrap_or(0),
            ))
        })
        .collect()
}

/// What copying a library folder to `dest` involves. `dest` must be a new or
/// empty folder outside the library folder.
pub fn plan(conn: &Connection, root_id: i64, dest: &str) -> Result<Plan> {
    let (from, status) = root(conn, root_id)?;
    if status == "offline" || !Path::new(&from).is_dir() {
        return invalid("that music folder is offline; connect it first");
    }
    let to = PathBuf::from(dest.trim());
    if dest.trim().is_empty() || !to.is_absolute() {
        return invalid("choose where the library should go");
    }
    if to.exists() && std::fs::read_dir(&to)?.next().is_some() {
        return invalid(
            "choose a new or empty folder for the copy, so nothing there is overwritten",
        );
    }
    let (fk, tk) = (
        paths::path_key(Path::new(&from)).unwrap_or_default(),
        paths::path_key(&to).unwrap_or_default(),
    );
    if paths::key_is_within(&tk, &fk) || paths::key_is_within(&fk, &tk) {
        return invalid("the new location can't be inside the old one (or the other way round)");
    }
    let clash: Option<i64> = conn
        .query_row(
            "SELECT id FROM library_roots WHERE path_key=?1",
            params![tk],
            |r| r.get(0),
        )
        .optional()?;
    if clash.is_some() {
        return invalid("that folder is already one of your music folders");
    }
    let fs = files(Path::new(&from));
    let bytes: u64 = fs.iter().map(|f| f.2).sum();
    let tracks: i64 = conn.query_row(
        "SELECT COUNT(*) FROM tracks WHERE root_id=?1",
        params![root_id],
        |r| r.get(0),
    )?;
    let free = vcopy::free_space(&to);
    Ok(Plan {
        root_id,
        from,
        to: to.to_string_lossy().to_string(),
        files: fs.len() as u64,
        bytes,
        tracks,
        free_bytes: free,
        enough_space: free
            .map(|f| f > bytes + bytes / 50 + 50 * 1024 * 1024)
            .unwrap_or(true),
    })
}

/// Copy every file with verification. Records the move; does not switch.
pub fn copy(db_path: &Path, plan: &Plan, ctl: &ScanControl, p: &Progress) -> Result<()> {
    if !plan.enough_space {
        return invalid("there isn't enough free space at the new location");
    }
    let from = PathBuf::from(&plan.from);
    let to = PathBuf::from(&plan.to);
    std::fs::create_dir_all(&to)?;
    let fs = files(&from);
    lock(p).total = fs.len() as u64;
    let mut errors = vec![];
    let mut bytes = 0u64;
    for (src, rel, _) in &fs {
        if ctl.cancel.load(Ordering::Relaxed) {
            return invalid("the copy was cancelled; the new folder holds a partial copy and the library was not switched");
        }
        match vcopy::copy_verified(src, &to.join(rel), Some(ctl)) {
            Ok(c) => bytes += c.bytes,
            Err(e) => {
                errors.push(format!("{}: {e}", src.display()));
                lock(p).errors += 1;
            }
        }
        lock(p).done += 1;
    }
    let conn = crate::db::open(db_path)?;
    let ok = errors.is_empty();
    conn.execute(
        "INSERT INTO library_moves(root_id, old_path, new_path, files, bytes, copied_at) VALUES (?1,?2,?3,?4,?5,?6)",
        params![plan.root_id, plan.from, plan.to, fs.len() as i64, bytes as i64, if ok { Some(now_ms()) } else { None }],
    )?;
    let id = conn.last_insert_rowid();
    lock(p).result = Some(
        json!({"move_id": id, "files": fs.len(), "bytes": bytes, "ok": ok, "errors": errors.iter().take(20).collect::<Vec<_>>()}),
    );
    if !ok {
        return invalid(format!(
            "{} file(s) couldn't be copied; the library was not switched",
            errors.len()
        ));
    }
    Ok(())
}

fn repoint(conn: &Connection, root_id: i64, from: &str, to: &str) -> Result<usize> {
    let tx = conn.unchecked_transaction()?;
    let rows: Vec<(i64, String)> = {
        let mut st = tx.prepare("SELECT id, rel_path FROM tracks WHERE root_id=?1")?;
        let v = st
            .query_map(params![root_id], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        v
    };
    for (id, rel) in &rows {
        let p = Path::new(to).join(rel.replace(['/', '\\'], std::path::MAIN_SEPARATOR_STR));
        let ps = p.to_string_lossy().to_string();
        tx.execute(
            "UPDATE tracks SET path=?1, path_key=?2 WHERE id=?3",
            params![ps, paths::path_key_with(&ps, paths::CASE_INSENSITIVE), id],
        )?;
    }
    tx.execute(
        "UPDATE library_roots SET path=?1, path_key=?2, status='online' WHERE id=?3",
        params![
            to,
            paths::path_key_with(to, paths::CASE_INSENSITIVE),
            root_id
        ],
    )?;
    let _ = from;
    tx.commit()?;
    Ok(rows.len())
}

/// Point the catalogue at the verified copy. Each present track's file must
/// be at the new location with the same size.
pub fn switch(conn: &Connection, move_id: i64) -> Result<Value> {
    let (root_id, old, new, copied, switched): (i64, String, String, Option<i64>, Option<i64>) = conn
        .query_row("SELECT root_id, old_path, new_path, copied_at, switched_at FROM library_moves WHERE id=?1", params![move_id], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })
        .optional()?
        .ok_or_else(|| Error::NotFound("library move".into()))?;
    if copied.is_none() {
        return invalid("the copy didn't finish cleanly, so the library can't be switched to it");
    }
    if switched.is_some() {
        return invalid("already switched");
    }
    let (cur, _) = root(conn, root_id)?;
    if cur != old {
        return invalid("that music folder has changed since the copy");
    }
    let mut missing = vec![];
    {
        let mut st = conn.prepare(
            "SELECT rel_path, file_size FROM tracks WHERE root_id=?1 AND presence='present'",
        )?;
        for r in st.query_map(params![root_id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
        })? {
            let (rel, size) = r?;
            let p = Path::new(&new).join(rel.replace(['/', '\\'], std::path::MAIN_SEPARATOR_STR));
            if std::fs::metadata(&p)
                .map(|m| m.len() as i64 != size)
                .unwrap_or(true)
            {
                missing.push(rel);
            }
        }
    }
    if !missing.is_empty() {
        return invalid(format!("{} track(s) aren't at the new location with the same size (first: {}); nothing was switched", missing.len(), missing[0]));
    }
    let n = repoint(conn, root_id, &old, &new)?;
    conn.execute(
        "UPDATE library_moves SET switched_at=?1 WHERE id=?2",
        params![now_ms(), move_id],
    )?;
    Ok(json!({"tracks": n, "new_path": new, "old_path": old,
        "note": "The catalogue now uses the new location. The old files are still there; delete them yourself when you're sure. Serato still points at the old paths until you write crates for the new location."}))
}

/// Go back to the old location (it must still exist).
pub fn switch_back(conn: &Connection, move_id: i64) -> Result<Value> {
    let (root_id, old, new, switched, back): (i64, String, String, Option<i64>, Option<i64>) = conn
        .query_row("SELECT root_id, old_path, new_path, switched_at, switched_back_at FROM library_moves WHERE id=?1", params![move_id], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })
        .optional()?
        .ok_or_else(|| Error::NotFound("library move".into()))?;
    if switched.is_none() || back.is_some() {
        return invalid("this move isn't switched over");
    }
    if !Path::new(&old).is_dir() {
        return invalid("the old folder isn't there any more, so the library can't go back to it");
    }
    let n = repoint(conn, root_id, &new, &old)?;
    conn.execute(
        "UPDATE library_moves SET switched_back_at=?1 WHERE id=?2",
        params![now_ms(), move_id],
    )?;
    Ok(json!({"tracks": n, "path": old}))
}

pub fn list(conn: &Connection) -> Result<Vec<Value>> {
    let mut st = conn.prepare("SELECT id, root_id, old_path, new_path, files, bytes, copied_at, switched_at, switched_back_at FROM library_moves ORDER BY id DESC")?;
    let v = st
        .query_map([], |r| {
            Ok(json!({"id": r.get::<_, i64>(0)?, "root_id": r.get::<_, i64>(1)?, "old_path": r.get::<_, String>(2)?, "new_path": r.get::<_, String>(3)?,
                "files": r.get::<_, i64>(4)?, "bytes": r.get::<_, i64>(5)?, "copied_at": r.get::<_, Option<i64>>(6)?,
                "switched_at": r.get::<_, Option<i64>>(7)?, "switched_back_at": r.get::<_, Option<i64>>(8)?}))
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}
