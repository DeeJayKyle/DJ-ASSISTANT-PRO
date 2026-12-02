//! Migration from DJ Assistant 2.x (the Flutter app, and 1.x before it).
//!
//! The old data folder is only ever read. Every step works on a staged copy:
//!
//! 1. **Find**: list 2.x catalogues (`accounts.json`, `catalogue.sqlite3`,
//!    `accounts/<id>/catalogue.sqlite3`).
//! 2. **Stage**: copy the database and its `-wal`/`-shm` files into the new
//!    app's data folder, hashing the source before and after; if it changed
//!    during the copy (2.x still running) the stage is refused.
//! 3. **Dry run**: open the staged copy (never the original), check its
//!    integrity and schema, count every table and list what can't be mapped.
//! 4. **Import** (only after approval): re-stage, confirm the source is the
//!    one that was dry-run, put the copy in a new account's folder, upgrade it
//!    with the normal migrations, apply the safety defaults (file changes,
//!    online services and AI off), then verify every count matches.
//! 5. **Roll back**: remove the new account. The 2.x data was never touched.
//!
//! 2.x catalogues use the same schema as this app up to version 9, so ids,
//! paths, crates, rules, ratings, tags, notes, corrections and analysis are
//! carried over as they are, not converted.
use crate::accounts::Session;
use crate::db::now_ms;
use crate::error::{invalid, Error, Result};
use rusqlite::{Connection, OpenFlags};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

/// The 2.x (and 1.x) data folder name under %APPDATA%.
pub const OLD_APP_DIR: &str = "com.deejaykyle.djassistant";
/// Highest 2.x schema this importer understands.
pub const MAX_SOURCE_SCHEMA: i64 = 9;

/// Settings this app reads; anything else is reported as not carried over.
const KNOWN_SETTINGS: &[&str] = &[
    "ai_custom_url", "ai_local_model", "ai_local_url", "ai_model", "ai_online_last", "ai_provider", "allow_file_changes",
    "auto_fix_min", "auto_prep", "auto_update", "chat_open", "gig_mode", "key_notation", "labels_json", "learning_enabled",
    "low_bitrate_kbps", "motion", "premium_ui", "privacy_acknowledged", "scan_video", "surface", "theme", "ui_prefs", "watch_enabled",
];

/// Tables whose rows are compared before and after import.
const COUNTED: &[&str] = &[
    "library_roots", "tracks", "track_user", "track_tags", "crates", "crate_tracks", "suggestions", "analysis", "settings",
    "duplicate_reviews", "play_history", "set_plans", "change_log", "file_ops", "hidden_tracks", "suggestion_decisions",
    "online_album_votes", "file_sync_queue", "serato_sync_queue", "discovery_items", "followed", "pref_feedback", "gigs", "gig_events",
];

pub fn default_source_dir() -> Option<PathBuf> {
    std::env::var_os("APPDATA").map(|a| PathBuf::from(a).join(OLD_APP_DIR))
}

/// 2.x catalogues in `dir` with their account names (read-only).
pub fn find(dir: &Path) -> Result<Vec<Value>> {
    if !dir.is_dir() {
        return Ok(vec![]);
    }
    let mut out = vec![];
    let names: BTreeMap<String, String> = std::fs::read_to_string(dir.join("accounts.json"))
        .ok()
        .and_then(|t| serde_json::from_str::<Value>(&t).ok())
        .and_then(|v| v.get("accounts").and_then(Value::as_array).cloned())
        .unwrap_or_default()
        .iter()
        .filter_map(|a| Some((a.get("id")?.as_str()?.to_string(), a.get("name")?.as_str()?.to_string())))
        .collect();
    let mut add = |id: &str, p: PathBuf| {
        if p.is_file() {
            let meta = std::fs::metadata(&p).ok();
            out.push(json!({
                "id": id, "name": names.get(id).cloned().unwrap_or_else(|| if id == "main" { "My library".into() } else { id.to_string() }),
                "path": p.to_string_lossy(), "bytes": meta.as_ref().map(|m| m.len()),
                "modified": meta.and_then(|m| m.modified().ok()).and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis() as i64),
            }));
        }
    };
    add("main", dir.join("catalogue.sqlite3"));
    if let Ok(rd) = std::fs::read_dir(dir.join("accounts")) {
        let mut ids: Vec<String> = rd.filter_map(|e| e.ok()).filter(|e| e.path().is_dir()).map(|e| e.file_name().to_string_lossy().to_string()).collect();
        ids.sort();
        for id in ids {
            add(&id, dir.join("accounts").join(&id).join("catalogue.sqlite3"));
        }
    }
    Ok(out)
}

fn hash_set(db: &Path) -> Result<String> {
    let mut h = blake3::Hasher::new();
    for suffix in ["", "-wal"] {
        let p = PathBuf::from(format!("{}{suffix}", db.display()));
        if p.is_file() {
            h.update(suffix.as_bytes());
            let mut f = std::fs::File::open(&p)?;
            std::io::copy(&mut f, &mut h)?;
        }
    }
    Ok(h.finalize().to_hex().to_string())
}

/// Copy the database (and WAL) into `staging`, refusing if it changed meanwhile.
pub fn stage(source: &Path, staging: &Path) -> Result<(PathBuf, String)> {
    if !source.is_file() {
        return invalid("that 2.x catalogue no longer exists");
    }
    std::fs::create_dir_all(staging)?;
    let before = hash_set(source)?;
    let copy = staging.join("source-copy.sqlite3");
    for suffix in ["", "-wal", "-shm"] {
        let from = PathBuf::from(format!("{}{suffix}", source.display()));
        let to = PathBuf::from(format!("{}{suffix}", copy.display()));
        let _ = std::fs::remove_file(&to);
        if from.is_file() {
            std::fs::copy(&from, &to)?;
        }
    }
    let after = hash_set(source)?;
    if before != after || hash_set(&copy)? != before {
        return invalid("the 2.x catalogue changed while it was being copied. Close DJ Assistant 2.x and try again.");
    }
    Ok((copy, before))
}

fn table_exists(c: &Connection, t: &str) -> bool {
    c.query_row("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1", [t], |_| Ok(())).is_ok()
}

pub fn counts(c: &Connection) -> Result<BTreeMap<String, i64>> {
    let mut m = BTreeMap::new();
    for t in COUNTED {
        if table_exists(c, t) {
            m.insert(t.to_string(), c.query_row(&format!("SELECT COUNT(*) FROM \"{t}\""), [], |r| r.get(0))?);
        }
    }
    Ok(m)
}

/// Inspect a staged copy: integrity, schema, counts, and what won't carry over.
pub fn inspect(copy: &Path) -> Result<Value> {
    // The staged copy is ours; open it read-write so the WAL is folded in.
    let c = Connection::open_with_flags(copy, OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX)?;
    c.pragma_update(None, "trusted_schema", "OFF")?;
    let ok: String = c.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
    let version: i64 = c.pragma_query_value(None, "user_version", |r| r.get(0))?;
    let mut problems = vec![];
    if ok != "ok" {
        problems.push(format!("integrity check failed: {ok}"));
    }
    if version > MAX_SOURCE_SCHEMA {
        problems.push(format!("this catalogue uses schema {version}, newer than this importer knows ({MAX_SOURCE_SCHEMA})"));
    }
    if version < 1 || !table_exists(&c, "tracks") {
        problems.push("this doesn't look like a DJ Assistant catalogue".into());
    }
    let counts = counts(&c)?;
    let mut unmapped = vec![];
    let mut reset = vec![];
    if table_exists(&c, "settings") {
        let rows: Vec<(String, String)> = c.prepare("SELECT key, value FROM settings")?.query_map([], |r| Ok((r.get(0)?, r.get::<_, Option<String>>(1)?.unwrap_or_default())))?.collect::<rusqlite::Result<_>>()?;
        for (k, v) in rows {
            if k == "sync_to_files" {
                reset.push(json!({"setting": k, "was": v, "now": "not used", "why": "2.x wrote tags into your files during analysis by default. Here every file change is previewed and approved first."}));
            } else if k == "allow_file_changes" && v == "1" {
                reset.push(json!({"setting": k, "was": "on", "now": "off", "why": "File changes start off in the new app; switch them on in Settings when you need them."}));
            } else if k.starts_with("svc_") && v == "1" {
                reset.push(json!({"setting": k, "was": "on", "now": "off", "why": "Online services are opt-in again in the new app; each says what it sends."}));
            } else if k == "ai_provider" && v != "off" {
                reset.push(json!({"setting": k, "was": v, "now": "off", "why": "The assistant's AI is opt-in again in the new app."}));
            } else if !KNOWN_SETTINGS.contains(&k.as_str()) && !k.starts_with("svc_") {
                unmapped.push(json!({"setting": k, "value": v.chars().take(80).collect::<String>()}));
            }
        }
    }
    let pending = |t: &str| -> i64 {
        if !table_exists(&c, t) {
            return 0;
        }
        c.query_row(&format!("SELECT COUNT(*) FROM \"{t}\""), [], |r| r.get(0)).unwrap_or(0)
    };
    let queues = json!({"file_sync_queue": pending("file_sync_queue"), "serato_sync_queue": pending("serato_sync_queue")});
    Ok(json!({
        "schema": version, "integrity": ok, "problems": problems, "counts": counts,
        "settings_reset": reset, "settings_unmapped": unmapped, "pending_queues": queues,
        "notes": [
            "Credentials (API keys) live in Windows Credential Manager under the 2.x names and are not copied. Enter them again in Settings if you use online services.",
            "Queued file or Serato updates from 2.x are kept for reference but are not applied.",
            "Your 2.x data folder is not changed. DJ Assistant 2.x keeps working.",
        ],
    }))
}

fn staging_dir(session: &Session) -> PathBuf {
    session.base().join("migration").join(format!("{}", now_ms()))
}

fn registry(session: &Session) -> PathBuf {
    session.base().join("migrations.json")
}

fn read_registry(session: &Session) -> Vec<Value> {
    std::fs::read_to_string(registry(session)).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

/// Dry run: stage and inspect. Nothing is imported.
pub fn dry_run(session: &Session, source: &Path) -> Result<Value> {
    let dir = staging_dir(session);
    let (copy, hash) = stage(source, &dir)?;
    let mut report = inspect(&copy)?;
    let already = read_registry(session).into_iter().find(|r| r["source_hash"] == json!(hash) && session.accounts().iter().any(|a| json!(a.id) == r["account_id"]));
    report["source"] = json!(source.to_string_lossy());
    report["source_hash"] = json!(hash);
    report["already_imported"] = already.unwrap_or(Value::Null);
    // The staged copy is scratch; it is made again for the real import.
    let _ = std::fs::remove_dir_all(&dir);
    Ok(report)
}

/// Import a 2.x catalogue into a new account. `expected_hash` must match the
/// dry run (the source must not have changed since it was reviewed).
pub fn import(session: &Session, source: &Path, name: &str, expected_hash: &str, again: bool) -> Result<Value> {
    import_as(session, source, None, name, Some((expected_hash, again)), false)
}

/// The import itself. `check` is the dry run's hash and the "again" choice
/// (None when taking over 2.x, where nothing was reviewed and nothing exists
/// yet). `keep_settings` keeps every 2.x setting as it was (an update), instead
/// of the safety defaults used when importing next to existing accounts.
fn import_as(
    session: &Session,
    source: &Path,
    want_id: Option<&str>,
    name: &str,
    check: Option<(&str, bool)>,
    keep_settings: bool,
) -> Result<Value> {
    let (expected_hash, again) = match check {
        Some((h, a)) => (Some(h), a),
        None => (None, false),
    };
    let started = now_ms();
    let dir = staging_dir(session);
    let (copy, hash) = stage(source, &dir)?;
    if expected_hash.is_some_and(|h| h != hash) {
        let _ = std::fs::remove_dir_all(&dir);
        return invalid("the 2.x catalogue changed since the dry run. Run the dry run again and review it.");
    }
    if !again {
        if let Some(r) = read_registry(session).into_iter().find(|r| r["source_hash"] == json!(hash) && session.accounts().iter().any(|a| json!(a.id) == r["account_id"])) {
            let _ = std::fs::remove_dir_all(&dir);
            return Err(Error::Invalid(format!("this exact catalogue was already imported as “{}”. Import again only if you mean to make a second copy.", r["account_name"].as_str().unwrap_or("another account"))));
        }
    }
    let report = inspect(&copy)?;
    if !report["problems"].as_array().map(|p| p.is_empty()).unwrap_or(false) {
        let _ = std::fs::remove_dir_all(&dir);
        return Err(Error::Invalid(format!("not imported: {}", report["problems"])));
    }
    let before = report["counts"].clone();
    // Fold the WAL into the copy and checkpoint, so one file carries everything.
    {
        let c = Connection::open(&copy)?;
        c.pragma_update(None, "journal_mode", "DELETE")?;
    }
    let acct = session.create_from_file_as(want_id, name, &copy)?;
    let app = session.app().ok_or_else(|| Error::Invalid("the new account didn't open".into()))?;
    let after = {
        let conn = app.conn_for_migration();
        if !keep_settings {
            // Safety defaults (see the report): file changes, online services, AI off.
            conn.execute("UPDATE settings SET value='0' WHERE key='allow_file_changes' OR key='sync_to_files' OR (key LIKE 'svc\\_%' ESCAPE '\\')", [])?;
            conn.execute("UPDATE settings SET value='off' WHERE key='ai_provider'", [])?;
        }
        let after = counts(&conn)?;
        conn.execute(
            "INSERT INTO migration_runs(source_path, source_hash, backup_path, started_at, finished_at, status, report_json) VALUES (?1,?2,?3,?4,?5,'done',?6)",
            rusqlite::params![source.to_string_lossy(), hash, copy.to_string_lossy(), started, now_ms(), report.to_string()],
        )?;
        after
    };
    // Every table that existed must have the same number of rows.
    let mut mismatches = vec![];
    for (t, n) in before.as_object().cloned().unwrap_or_default() {
        let got = after.get(&t).copied();
        if got != n.as_i64() {
            mismatches.push(json!({"table": t, "before": n, "after": got}));
        }
    }
    let verified = mismatches.is_empty();
    let mut reg = read_registry(session);
    reg.push(json!({"source_path": source.to_string_lossy(), "source_hash": hash, "account_id": acct.id, "account_name": acct.name, "at": now_ms(), "verified": verified}));
    let tmp = registry(session).with_extension("json.tmp");
    std::fs::write(&tmp, serde_json::to_vec_pretty(&reg)?)?;
    std::fs::rename(&tmp, registry(session))?;
    // Keep the staged copy as the verified backup of what was imported.
    Ok(json!({
        "account": acct, "verified": verified, "mismatches": mismatches, "counts_before": before, "counts_after": after,
        "backup_of_source": copy.to_string_lossy(), "report": report,
        "rollback": "To undo, remove this account in Settings → Accounts. Your 2.x data was never changed.",
    }))
}

/// File (in the app's data folder) recording the automatic takeover of a 2.x
/// library, so it runs once and the app can say what happened.
pub const UPGRADE_MARKER: &str = "upgraded-from-2x.json";

/// Updating from 2.x: on the first start with no accounts, every 2.x account
/// in `old_dir` becomes an account here with the same name, settings, crates,
/// analysis and edits, and the account last used in 2.x opens. Each catalogue
/// is copied (hash-checked), verified row by row, and the 2.x files are only
/// read, so 2.x data stays as it was. Runs at most once; returns the report
/// (also written to [`UPGRADE_MARKER`]), or None when there was nothing to do.
pub fn take_over(session: &Session, old_dir: &Path) -> Result<Option<Value>> {
    let marker = session.base().join(UPGRADE_MARKER);
    if marker.exists() || !session.accounts().is_empty() {
        return Ok(None);
    }
    let found = find(old_dir)?;
    if found.is_empty() {
        return Ok(None);
    }
    let last_2x: Option<String> = std::fs::read_to_string(old_dir.join("accounts.json"))
        .ok()
        .and_then(|t| serde_json::from_str::<Value>(&t).ok())
        .and_then(|v| v.get("last").and_then(Value::as_str).map(str::to_string));
    let mut results = vec![];
    let mut open_id: Option<String> = None;
    for c in &found {
        let id2 = c["id"].as_str().unwrap_or_default().to_string();
        let name = c["name"].as_str().unwrap_or("My library").to_string();
        let path = PathBuf::from(c["path"].as_str().unwrap_or_default());
        match import_as(session, &path, Some(&id2), &name, None, true) {
            Ok(r) => {
                let new_id = r["account"]["id"].as_str().unwrap_or_default().to_string();
                if last_2x.as_deref() == Some(id2.as_str()) || open_id.is_none() {
                    open_id = Some(new_id.clone());
                }
                results.push(json!({
                    "name": name, "account_id": new_id, "verified": r["verified"],
                    "mismatches": r["mismatches"], "tracks": r["counts_after"]["tracks"],
                    "crates": r["counts_after"]["crates"],
                }));
            }
            Err(e) => results.push(json!({"name": name, "error": e.to_string(), "source": path.to_string_lossy()})),
        }
    }
    if let Some(id) = &open_id {
        session.switch(id)?;
    }
    let ok = results.iter().all(|r| r.get("error").is_none() && r["verified"] == json!(true));
    let report = json!({
        "at": now_ms(), "from": old_dir.to_string_lossy(), "ok": ok, "accounts": results, "seen": false,
        "note": "Your DJ Assistant 2.x library was brought into this version. The 2.x files were only read and are kept as they were.",
    });
    // Recorded once something came over; if nothing could be brought over
    // (2.x still writing, say), it is tried again on the next start.
    if open_id.is_some() {
        let tmp = marker.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(&report)?)?;
        std::fs::rename(&tmp, &marker)?;
    }
    Ok(Some(report))
}

/// The takeover report, if there was one.
pub fn upgrade_report(session: &Session) -> Value {
    std::fs::read_to_string(session.base().join(UPGRADE_MARKER))
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or(Value::Null)
}

/// Mark the takeover report as seen (the app stops showing it).
pub fn upgrade_report_seen(session: &Session) -> Result<Value> {
    let p = session.base().join(UPGRADE_MARKER);
    let mut r = upgrade_report(session);
    if r.is_object() {
        r["seen"] = json!(true);
        let tmp = p.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(&r)?)?;
        std::fs::rename(&tmp, &p)?;
    }
    Ok(r)
}

pub fn history(session: &Session) -> Vec<Value> {
    read_registry(session)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::online::{MemorySecrets, NoOnline};
    use std::sync::Arc;

    /// A 2.x-shaped catalogue: schema 9 with data, plus the lazily created
    /// 2.7 tables and settings, made by the real migrations 1..9.
    fn old_catalogue(dir: &Path) -> PathBuf {
        let p = dir.join("catalogue.sqlite3");
        let c = Connection::open(&p).unwrap();
        for sql in &crate::db::MIGRATIONS[..9] {
            c.execute_batch(sql).unwrap();
        }
        c.pragma_update(None, "user_version", 9).unwrap();
        c.pragma_update(None, "journal_mode", "WAL").unwrap();
        c.execute_batch(
            "INSERT INTO library_roots(id, path, path_key, added_at) VALUES (7, '/m', '/m', 1);
             INSERT INTO tracks(id, uid, root_id, path, path_key, rel_path, file_name, extension, file_size, read_status, first_seen_at, last_seen_at, title)
               VALUES (42, 'u42', 7, '/m/Ünï – a.mp3', '/m/ünï – a.mp3', 'Ünï – a.mp3', 'Ünï – a.mp3', 'mp3', 10, 'ok', 1, 1, 'Ünï');
             INSERT INTO track_user(track_id, rating, notes, event, updated_at) VALUES (42, 5, 'peak time', 'Wedding', 1);
             INSERT INTO crates(id, name, kind, created_at, updated_at) VALUES (3, 'Warm up', 'manual', 1, 1);
             INSERT INTO crate_tracks(crate_id, track_id, position, added_at) VALUES (3, 42, 0, 1);
             INSERT INTO settings(key, value) VALUES ('sync_to_files','1'),('allow_file_changes','1'),('svc_musicbrainz','1'),('theme','light'),('flutter_only_thing','x');
             CREATE TABLE file_sync_queue(id INTEGER PRIMARY KEY, track_id INTEGER, payload TEXT);
             INSERT INTO file_sync_queue(track_id, payload) VALUES (42, '{}');",
        )
        .unwrap();
        std::mem::forget(c); // leave the WAL un-checkpointed, as a running app would
        p
    }

    #[test]
    fn dry_run_then_import_verifies_and_never_touches_the_source() {
        let tmp = tempfile::tempdir().unwrap();
        let old_dir = tmp.path().join("old");
        std::fs::create_dir_all(&old_dir).unwrap();
        let src = old_catalogue(&old_dir);
        let src_hash = hash_set(&src).unwrap();
        let found = find(&old_dir).unwrap();
        assert_eq!(found.len(), 1);

        let s = Session::open(&tmp.path().join("new"), Arc::new(NoOnline), Arc::new(MemorySecrets::default())).unwrap();
        let dry = dry_run(&s, &src).unwrap();
        assert_eq!(dry["problems"], json!([]));
        assert_eq!(dry["counts"]["tracks"], 1);
        assert_eq!(dry["pending_queues"]["file_sync_queue"], 1);
        assert!(dry["settings_unmapped"].to_string().contains("flutter_only_thing"));
        assert!(dry["settings_reset"].to_string().contains("sync_to_files"));
        // dry run imports nothing
        assert!(s.accounts().is_empty());

        // a changed source is refused
        assert!(import(&s, &src, "From 2.x", "not-the-hash", false).is_err());
        let r = import(&s, &src, "From 2.x", dry["source_hash"].as_str().unwrap(), false).unwrap();
        assert_eq!(r["verified"], true, "{r}");
        assert_eq!(hash_set(&src).unwrap(), src_hash, "source never modified");

        // ids, paths, user data and crates survive as they were
        let d = s.dispatch("track_detail", json!({"id": 42})).unwrap();
        assert_eq!(d["row"]["path"], "/m/Ünï – a.mp3");
        assert_eq!(d["mine"]["rating"], 5);
        assert_eq!(d["mine"]["event"], "Wedding");
        let crates = s.dispatch("list_crates", json!({})).unwrap();
        assert_eq!(crates[0]["name"], "Warm up");
        assert_eq!(crates[0]["track_count"], 1);
        let st = s.dispatch("get_settings", json!({})).unwrap();
        assert_eq!(st["allow_file_changes"], false);
        assert_eq!(st["theme"], "light");

        // repeat-safe: the same source is refused unless asked to copy again
        let e = import(&s, &src, "Again", dry["source_hash"].as_str().unwrap(), false).unwrap_err();
        assert!(e.to_string().contains("already imported"));
        assert_eq!(history(&s).len(), 1);

        // rollback = remove the account; the source is still intact
        let id = r["account"]["id"].as_str().unwrap().to_string();
        s.create("Spare").unwrap();
        s.delete(&id).unwrap();
        assert_eq!(hash_set(&src).unwrap(), src_hash);
        // after rollback it can be imported again
        assert!(import(&s, &src, "From 2.x", dry["source_hash"].as_str().unwrap(), false).is_ok());
    }

    #[test]
    fn updating_from_2x_takes_over_every_account_once() {
        let tmp = tempfile::tempdir().unwrap();
        let old = tmp.path().join("com.deejaykyle.djassistant");
        std::fs::create_dir_all(old.join("accounts").join("a1b2c3")).unwrap();
        let main_src = old_catalogue(&old);
        let second = old_catalogue(&old.join("accounts").join("a1b2c3"));
        std::fs::write(
            old.join("accounts.json"),
            r#"{"accounts":[{"id":"main","name":"Herb's main"},{"id":"a1b2c3","name":"Weddings"}],"last":"a1b2c3"}"#,
        )
        .unwrap();
        let (h1, h2) = (hash_set(&main_src).unwrap(), hash_set(&second).unwrap());

        let s = Session::open(&old.join("v3"), Arc::new(NoOnline), Arc::new(MemorySecrets::default())).unwrap();
        let r = take_over(&s, &old).unwrap().expect("takes over");
        assert_eq!(r["ok"], true, "{r}");
        let names: Vec<String> = s.accounts().iter().map(|a| a.name.clone()).collect();
        assert_eq!(names, ["Herb's main", "Weddings"]);
        // same ids as 2.x; the account last used in 2.x is open
        assert_eq!(s.current_id().as_deref(), Some("a1b2c3"));
        assert!(s.catalogue_path("main").starts_with(old.join("v3")));
        // an update keeps settings exactly as they were
        let st = s.dispatch("get_settings", json!({})).unwrap();
        assert_eq!(st["allow_file_changes"], true);
        assert_eq!(st["theme"], "light");
        let crates = s.dispatch("list_crates", json!({})).unwrap();
        assert_eq!(crates[0]["name"], "Warm up");
        // 2.x files only read
        assert_eq!(hash_set(&main_src).unwrap(), h1);
        assert_eq!(hash_set(&second).unwrap(), h2);
        // reported once, then marked seen; never runs twice
        assert_eq!(upgrade_report(&s)["seen"], false);
        upgrade_report_seen(&s).unwrap();
        assert_eq!(upgrade_report(&s)["seen"], true);
        drop(s);
        let s = Session::open(&old.join("v3"), Arc::new(NoOnline), Arc::new(MemorySecrets::default())).unwrap();
        assert!(take_over(&s, &old).unwrap().is_none());
        assert_eq!(s.accounts().len(), 2);
        assert_eq!(s.current_id().as_deref(), Some("a1b2c3"));
    }

    #[test]
    fn a_fresh_install_has_nothing_to_take_over() {
        let tmp = tempfile::tempdir().unwrap();
        let s = Session::open(&tmp.path().join("v3"), Arc::new(NoOnline), Arc::new(MemorySecrets::default())).unwrap();
        assert!(take_over(&s, &tmp.path().join("missing")).unwrap().is_none());
        assert!(take_over(&s, tmp.path()).unwrap().is_none()); // no catalogue there
        assert!(s.accounts().is_empty());
        assert_eq!(upgrade_report(&s), Value::Null);
    }

    #[test]
    fn newer_or_foreign_databases_are_refused() {
        let tmp = tempfile::tempdir().unwrap();
        let p = tmp.path().join("x.sqlite3");
        let c = Connection::open(&p).unwrap();
        c.execute_batch("CREATE TABLE notes(x); PRAGMA user_version=3;").unwrap();
        drop(c);
        let r = inspect(&p).unwrap();
        assert!(r["problems"].to_string().contains("doesn't look like"));
        let c = Connection::open(&p).unwrap();
        c.execute_batch("PRAGMA user_version=99;").unwrap();
        drop(c);
        assert!(inspect(&p).unwrap()["problems"].to_string().contains("newer"));
    }
}
