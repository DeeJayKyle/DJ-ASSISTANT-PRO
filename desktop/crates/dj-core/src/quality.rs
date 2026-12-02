//! Quality clues from the Python worker: the frequency cut-off measurement for
//! Upgrades, stored per track with the file state it describes. Results are
//! clues, never proof, and are labelled that way everywhere they are shown.
use crate::db::{self, now_ms};
use crate::error::Result;
use crate::jobs::{lock, Progress};
use crate::scanner::ScanControl;
use crate::worker::{validate_spectrum, Worker, WorkerError};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::path::Path;
use std::sync::atomic::Ordering;
use std::time::Duration;

pub const SPECTRUM_TASK: &str = "spectrum";
pub const SPECTRUM_VERSION: i64 = 1;

/// Which tracks a spectrum run covers: the given ids, or every present lossy
/// track (plus lossless ones when `include_lossless`), skipping tracks whose
/// result is still current.
pub fn pick(conn: &Connection, ids: Option<&[i64]>, include_lossless: bool, force: bool) -> Result<Vec<(i64, String, i64, Option<i64>)>> {
    let mut sql = String::from(
        "SELECT t.id, t.path, t.file_size, t.file_mtime FROM tracks t \
         LEFT JOIN worker_results w ON w.track_id=t.id AND w.task='spectrum' \
         WHERE t.presence='present' AND t.removed_at IS NULL AND t.read_status='ok' AND t.media_kind='audio'",
    );
    if !include_lossless && ids.is_none() {
        sql.push_str(" AND COALESCE(t.lossless,0)=0");
    }
    if !force {
        sql.push_str(" AND (w.track_id IS NULL OR w.task_version<>?1 OR w.file_size IS NOT t.file_size OR w.file_mtime IS NOT t.file_mtime)");
    } else {
        sql.push_str(" AND ?1=?1");
    }
    if let Some(ids) = ids {
        if ids.is_empty() {
            return Ok(vec![]);
        }
        let list: Vec<String> = ids.iter().map(|i| i.to_string()).collect();
        sql.push_str(&format!(" AND t.id IN ({})", list.join(",")));
    }
    sql.push_str(" ORDER BY t.id");
    let mut st = conn.prepare(&sql)?;
    let rows = st
        .query_map(params![SPECTRUM_VERSION], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(rows)
}

fn store(conn: &Connection, id: i64, size: i64, mtime: Option<i64>, res: std::result::Result<Value, String>) -> Result<()> {
    let (status, json_, err) = match res {
        Ok(v) => ("ok", Some(v.to_string()), None),
        Err(e) => ("error", None, Some(e)),
    };
    conn.execute(
        "INSERT INTO worker_results(track_id,task,task_version,file_size,file_mtime,status,result_json,error,at) \
         VALUES(?1,'spectrum',?2,?3,?4,?5,?6,?7,?8) ON CONFLICT(track_id,task) DO UPDATE SET \
         task_version=excluded.task_version,file_size=excluded.file_size,file_mtime=excluded.file_mtime,\
         status=excluded.status,result_json=excluded.result_json,error=excluded.error,at=excluded.at",
        params![id, SPECTRUM_VERSION, size, mtime, status, json_, err, now_ms()],
    )?;
    Ok(())
}

/// Background job: measures each track through the worker, one at a time
/// (one worker process, so CPU use stays bounded), honouring pause/cancel.
pub fn run_spectrum_job(
    db_path: &Path,
    worker: &Worker,
    ids: Option<Vec<i64>>,
    include_lossless: bool,
    force: bool,
    ctl: &ScanControl,
    p: &Progress,
) -> Result<()> {
    let conn = db::open(db_path)?;
    let todo = pick(&conn, ids.as_deref(), include_lossless, force)?;
    lock(p).total = todo.len() as u64;
    let (mut ok, mut failed) = (0u64, 0u64);
    for (id, path, size, mtime) in todo {
        if crate::jobs::wait_or_cancelled(ctl) {
            lock(p).message = Some(format!("Stopped. {ok} measured, {failed} could not be read."));
            return Ok(());
        }
        lock(p).message = Some(Path::new(&path).file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default());
        let r = worker.call(
            "spectrum",
            json!({"path": path, "max_seconds": 120}),
            Duration::from_secs(180),
            Some(&ctl.cancel),
        );
        match r {
            Err(WorkerError::Cancelled) => {
                lock(p).message = Some(format!("Stopped. {ok} measured, {failed} could not be read."));
                return Ok(());
            }
            Err(WorkerError::Unavailable(why)) => {
                return Err(crate::error::Error::Invalid(format!("the analysis worker is unavailable: {why}")));
            }
            Ok(v) => match validate_spectrum(&v) {
                Ok(clean) => {
                    store(&conn, id, size, mtime, Ok(clean))?;
                    ok += 1;
                }
                Err(why) => {
                    store(&conn, id, size, mtime, Err(format!("rejected invalid result: {why}")))?;
                    failed += 1;
                }
            },
            Err(e) => {
                store(&conn, id, size, mtime, Err(e.to_string()))?;
                failed += 1;
            }
        }
        let mut s = lock(p);
        s.done += 1;
        s.errors = failed;
    }
    lock(p).message = Some(format!("{ok} measured, {failed} could not be read."));
    let _ = ctl.cancel.load(Ordering::Relaxed);
    Ok(())
}

pub fn result_for(conn: &Connection, track_id: i64) -> Result<Value> {
    let r = conn
        .query_row(
            "SELECT w.status, w.result_json, w.error, w.at, (w.file_size IS t.file_size AND w.file_mtime IS t.file_mtime) \
             FROM worker_results w JOIN tracks t ON t.id=w.track_id WHERE w.track_id=?1 AND w.task='spectrum'",
            params![track_id],
            |r| {
                Ok(json!({
                    "status": r.get::<_, String>(0)?,
                    "result": r.get::<_, Option<String>>(1)?.and_then(|s| serde_json::from_str::<Value>(&s).ok()),
                    "error": r.get::<_, Option<String>>(2)?,
                    "at": r.get::<_, i64>(3)?,
                    "current": r.get::<_, bool>(4)?,
                }))
            },
        )
        .optional()?;
    Ok(r.unwrap_or(Value::Null))
}

/// Tracks whose latest spectrum result reads as a cut-off (or all checked
/// tracks when `reading` is None), worst first. Stale results are marked.
pub fn list(conn: &Connection, reading: Option<&str>, limit: i64) -> Result<Value> {
    let mut st = conn.prepare(
        "SELECT t.id, t.artist, t.title, t.format, t.bitrate_kbps, t.lossless, w.result_json, \
         (w.file_size IS t.file_size AND w.file_mtime IS t.file_mtime) \
         FROM worker_results w JOIN tracks t ON t.id=w.track_id \
         WHERE w.task='spectrum' AND w.status='ok' AND t.removed_at IS NULL \
         AND (?1 IS NULL OR json_extract(w.result_json,'$.reading')=?1) \
         ORDER BY json_extract(w.result_json,'$.cutoff_hz') ASC LIMIT ?2",
    )?;
    let rows = st
        .query_map(params![reading, limit.clamp(1, 5000)], |r| {
            let res: Option<Value> = r.get::<_, Option<String>>(6)?.and_then(|s| serde_json::from_str(&s).ok());
            Ok(json!({
                "track_id": r.get::<_, i64>(0)?, "artist": r.get::<_, Option<String>>(1)?, "title": r.get::<_, Option<String>>(2)?,
                "format": r.get::<_, Option<String>>(3)?, "bitrate_kbps": r.get::<_, Option<i64>>(4)?, "lossless": r.get::<_, Option<bool>>(5)?,
                "cutoff_hz": res.as_ref().and_then(|v| v.get("cutoff_hz").cloned()), "reading": res.as_ref().and_then(|v| v.get("reading").cloned()),
                "confidence": res.as_ref().and_then(|v| v.get("confidence").cloned()), "note": res.as_ref().and_then(|v| v.get("note").cloned()),
                "current": r.get::<_, bool>(7)?,
            }))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let counts: Vec<(String, i64)> = conn
        .prepare("SELECT json_extract(result_json,'$.reading'), COUNT(*) FROM worker_results WHERE task='spectrum' AND status='ok' GROUP BY 1")?
        .query_map([], |r| Ok((r.get::<_, Option<String>>(0)?.unwrap_or_default(), r.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(json!({"rows": rows, "counts": counts.into_iter().collect::<std::collections::BTreeMap<_, _>>()}))
}
