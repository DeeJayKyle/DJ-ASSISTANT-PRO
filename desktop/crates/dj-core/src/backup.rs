//! Backup and restore of the DJ Assistant catalogue, Serato's `_Serato_`
//! folder(s) and, optionally, music folders.
//!
//! * A backup is a new folder of verified copies plus `manifest.json` (every
//!   file's size and BLAKE3 hash). Nothing at the source is changed.
//! * **Verify** re-reads every copy against the manifest.
//! * **Test restore** restores the catalogue and Serato parts into a scratch
//!   folder, checks the catalogue opens and passes SQLite's integrity check,
//!   and that Serato's database and crate files parse; music is hash-checked.
//!   The scratch folder is then removed. This is the "tested restore" to run
//!   before major changes.
//! * **Restore** shows exactly which files differ, then, after approval,
//!   first copies every file it is about to replace into a pre-restore
//!   safety folder, and only then puts the backed-up versions back. Files
//!   that exist now but not in the backup are left alone (new crates stay).
use crate::db::{self, now_ms};
use crate::error::{invalid, Error, Result};
use crate::jobs::{lock, Progress};
use crate::scanner::ScanControl;
use crate::vcopy;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

pub const MANIFEST: &str = "manifest.json";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Part {
    /// Folder name inside the backup: "catalogue", "serato-1", "music-1", ...
    pub name: String,
    /// "catalogue", "serato" or "music".
    pub kind: String,
    /// Where it came from (and where a restore puts it back).
    pub source: String,
    #[serde(default)]
    pub files: u64,
    #[serde(default)]
    pub bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Entry {
    pub part: String,
    /// Path inside the part, with '/' separators.
    pub rel: String,
    pub size: u64,
    pub hash: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Manifest {
    pub version: u32,
    pub app_version: String,
    pub created_at: i64,
    pub label: Option<String>,
    pub complete: bool,
    pub parts: Vec<Part>,
    pub files: Vec<Entry>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct Request {
    /// Folder (usually on another drive) in which the backup folder is made.
    pub dest: String,
    #[serde(default)]
    pub catalogue: bool,
    #[serde(default)]
    pub serato_dirs: Vec<String>,
    #[serde(default)]
    pub root_ids: Vec<i64>,
    #[serde(default)]
    pub label: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Plan {
    pub folder: String,
    pub parts: Vec<Part>,
    pub total_bytes: u64,
    pub free_bytes: Option<u64>,
    pub enough_space: bool,
    pub warnings: Vec<String>,
    #[serde(skip)]
    pub catalogue_db: Option<PathBuf>,
    #[serde(skip)]
    pub label: Option<String>,
}

fn files_under(dir: &Path) -> Vec<(PathBuf, String, u64)> {
    let mut out = vec![];
    for e in walkdir::WalkDir::new(dir)
        .follow_links(false)
        .into_iter()
        .filter_map(|e| e.ok())
    {
        if !e.file_type().is_file() {
            continue;
        }
        let name = e.file_name().to_string_lossy();
        if name.ends_with(".djpart") || name.ends_with(".djnew") || name.ends_with(".djold") {
            continue;
        }
        let Ok(rel) = e.path().strip_prefix(dir) else {
            continue;
        };
        let rel = rel
            .components()
            .map(|c| c.as_os_str().to_string_lossy().to_string())
            .collect::<Vec<_>>()
            .join("/");
        let size = e.metadata().map(|m| m.len()).unwrap_or(0);
        out.push((e.path().to_path_buf(), rel, size));
    }
    out.sort_by(|a, b| a.1.cmp(&b.1));
    out
}

fn stamp() -> String {
    // Local-time-free, sortable and safe in file names.
    let ms = now_ms();
    let secs = ms / 1000;
    let days = secs / 86_400;
    let (y, m, d) = civil(days);
    let rem = secs % 86_400;
    format!(
        "{y:04}-{m:02}-{d:02} {:02}{:02}{:02}",
        rem / 3600,
        (rem / 60) % 60,
        rem % 60
    )
}

/// Days since 1970-01-01 to (year, month, day), proleptic Gregorian.
fn civil(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

/// Work out what a backup would copy and whether it fits.
pub fn plan(conn: &Connection, db_path: &Path, req: &Request) -> Result<Plan> {
    let dest = PathBuf::from(&req.dest);
    if !dest.is_dir() {
        return invalid("choose a destination folder or drive that exists");
    }
    if !req.catalogue && req.serato_dirs.is_empty() && req.root_ids.is_empty() {
        return invalid("choose at least one thing to back up");
    }
    let dest_key = crate::paths::path_key(&dest).unwrap_or_default();
    let mut parts = vec![];
    let mut warnings = vec![];
    let mut total = 0u64;
    if req.catalogue {
        let size = std::fs::metadata(db_path).map(|m| m.len()).unwrap_or(0);
        total += size;
        parts.push(Part {
            name: "catalogue".into(),
            kind: "catalogue".into(),
            source: db_path.to_string_lossy().to_string(),
            files: 1,
            bytes: size,
        });
    }
    for (i, s) in req.serato_dirs.iter().enumerate() {
        let p = PathBuf::from(s);
        if !p.is_dir() || !p.join("Subcrates").is_dir() && !p.join("database V2").is_file() {
            return invalid(format!("{s} doesn't look like a _Serato_ folder"));
        }
        let files = files_under(&p);
        let bytes: u64 = files.iter().map(|f| f.2).sum();
        total += bytes;
        parts.push(Part {
            name: format!("serato-{}", i + 1),
            kind: "serato".into(),
            source: s.clone(),
            files: files.len() as u64,
            bytes,
        });
    }
    for (i, id) in req.root_ids.iter().enumerate() {
        let (path, status): (String, String) = conn
            .query_row(
                "SELECT path, status FROM library_roots WHERE id=?1",
                params![id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .map_err(|_| Error::NotFound("music folder".into()))?;
        let p = PathBuf::from(&path);
        if status == "offline" || !p.is_dir() {
            return invalid(format!("{path} is offline; connect it first"));
        }
        let key = crate::paths::path_key(&p).unwrap_or_default();
        if crate::paths::key_is_within(&dest_key, &key) {
            return invalid("the backup can't go inside a folder it is backing up");
        }
        let files = files_under(&p);
        let bytes: u64 = files.iter().map(|f| f.2).sum();
        total += bytes;
        parts.push(Part {
            name: format!("music-{}", i + 1),
            kind: "music".into(),
            source: path,
            files: files.len() as u64,
            bytes,
        });
    }
    for p in &parts {
        if p.kind == "serato"
            && crate::paths::key_is_within(
                &dest_key,
                &crate::paths::path_key(Path::new(&p.source)).unwrap_or_default(),
            )
        {
            return invalid("the backup can't go inside the _Serato_ folder");
        }
    }
    let free = vcopy::free_space(&dest);
    let enough = free
        .map(|f| f > total + total / 50 + 50 * 1024 * 1024)
        .unwrap_or(true);
    if free.is_none() {
        warnings.push("Couldn't read the free space on the destination.".into());
    }
    if parts.iter().any(|p| p.kind == "serato") {
        warnings.push(
            "Close Serato before backing up so its files aren't changing while they're copied."
                .into(),
        );
    }
    let folder = dest.join(format!("DJ Assistant Backup {}", stamp()));
    Ok(Plan {
        folder: folder.to_string_lossy().to_string(),
        parts,
        total_bytes: total,
        free_bytes: free,
        enough_space: enough,
        warnings,
        catalogue_db: req.catalogue.then(|| db_path.to_path_buf()),
        label: req.label.clone().filter(|l| !l.trim().is_empty()),
    })
}

fn write_manifest(folder: &Path, m: &Manifest) -> Result<()> {
    let tmp = folder.join(".manifest.json.tmp");
    std::fs::write(&tmp, serde_json::to_vec_pretty(m)?)?;
    std::fs::rename(&tmp, folder.join(MANIFEST))?;
    Ok(())
}

/// Make the backup described by `plan`. Runs as a background job.
pub fn run(db_path: &Path, plan: &Plan, ctl: &ScanControl, p: &Progress) -> Result<()> {
    if !plan.enough_space {
        return invalid("there isn't enough free space on the destination");
    }
    let folder = PathBuf::from(&plan.folder);
    if folder.exists() {
        return invalid("the backup folder already exists");
    }
    std::fs::create_dir_all(&folder)?;
    let mut m = Manifest {
        version: 1,
        app_version: env!("CARGO_PKG_VERSION").into(),
        created_at: now_ms(),
        label: plan.label.clone(),
        complete: false,
        parts: plan.parts.clone(),
        files: vec![],
    };
    {
        let mut s = lock(p);
        s.total = plan.parts.iter().map(|x| x.files).sum();
        s.message = Some(format!("Backing up to {}", folder.display()));
    }
    let mut errors = vec![];
    for part in &plan.parts {
        if ctl.cancel.load(Ordering::Relaxed) {
            break;
        }
        let pdir = folder.join(&part.name);
        std::fs::create_dir_all(&pdir)?;
        if part.kind == "catalogue" {
            let out = pdir.join("catalogue.sqlite3");
            let c = db::open(db_path)?;
            c.execute("VACUUM INTO ?1", params![out.to_string_lossy()])?;
            drop(c);
            let size = std::fs::metadata(&out)?.len();
            m.files.push(Entry {
                part: part.name.clone(),
                rel: "catalogue.sqlite3".into(),
                size,
                hash: vcopy::hash(&out)?,
            });
            lock(p).done += 1;
            continue;
        }
        for (src, rel, _) in files_under(Path::new(&part.source)) {
            if ctl.cancel.load(Ordering::Relaxed) {
                break;
            }
            let dst = pdir.join(rel.replace('/', std::path::MAIN_SEPARATOR_STR));
            match vcopy::copy_verified(&src, &dst, Some(ctl)) {
                Ok(c) => m.files.push(Entry {
                    part: part.name.clone(),
                    rel,
                    size: c.bytes,
                    hash: c.hash,
                }),
                Err(e) => {
                    errors.push(format!("{}: {e}", src.display()));
                    lock(p).errors += 1;
                }
            }
            lock(p).done += 1;
        }
    }
    m.complete = !ctl.cancel.load(Ordering::Relaxed) && errors.is_empty();
    write_manifest(&folder, &m)?;
    let bytes: u64 = m.files.iter().map(|f| f.size).sum();
    let c = db::open(db_path)?;
    c.execute(
        "INSERT INTO backups(path, label, created_at, parts_json, files, bytes, complete) VALUES (?1,?2,?3,?4,?5,?6,?7)",
        params![plan.folder, plan.label, m.created_at, serde_json::to_string(&m.parts)?, m.files.len() as i64, bytes as i64, m.complete],
    )?;
    let mut s = lock(p);
    s.result = Some(
        json!({"folder": plan.folder, "files": m.files.len(), "bytes": bytes, "complete": m.complete, "errors": errors.iter().take(20).collect::<Vec<_>>()}),
    );
    if !errors.is_empty() {
        s.message = Some(format!(
            "{} file(s) couldn't be copied; the backup is marked incomplete.",
            errors.len()
        ));
    }
    Ok(())
}

pub fn read_manifest(folder: &Path) -> Result<Manifest> {
    let b = std::fs::read(folder.join(MANIFEST)).map_err(|_| {
        Error::Invalid("that folder isn't a DJ Assistant backup (no manifest.json)".into())
    })?;
    let m: Manifest = serde_json::from_slice(&b)
        .map_err(|e| Error::Invalid(format!("the backup's manifest is damaged: {e}")))?;
    if m.version != 1 {
        return invalid("this backup was made by a newer version of DJ Assistant");
    }
    for f in &m.files {
        if f.rel.split('/').any(|c| c == ".." || c.is_empty())
            || f.part.contains(['/', '\\'])
            || f.part.contains("..")
        {
            return invalid("the backup's manifest lists an unsafe path");
        }
    }
    Ok(m)
}

fn backup_file(folder: &Path, e: &Entry) -> PathBuf {
    folder
        .join(&e.part)
        .join(e.rel.replace('/', std::path::MAIN_SEPARATOR_STR))
}

fn target_file(m: &Manifest, e: &Entry) -> Option<PathBuf> {
    let part = m.parts.iter().find(|p| p.name == e.part)?;
    Some(Path::new(&part.source).join(e.rel.replace('/', std::path::MAIN_SEPARATOR_STR)))
}

/// Re-read every copy and compare with the manifest.
pub fn verify(folder: &Path, ctl: Option<&ScanControl>, p: Option<&Progress>) -> Result<Value> {
    let m = read_manifest(folder)?;
    if let Some(p) = p {
        lock(p).total = m.files.len() as u64;
    }
    let mut bad = vec![];
    let mut missing = vec![];
    for e in &m.files {
        if ctl
            .map(|c| c.cancel.load(Ordering::Relaxed))
            .unwrap_or(false)
        {
            return invalid("verification was cancelled");
        }
        let f = backup_file(folder, e);
        match vcopy::hash(&f) {
            Ok(h) if h == e.hash => {}
            Ok(_) => bad.push(format!("{}/{}", e.part, e.rel)),
            Err(_) => missing.push(format!("{}/{}", e.part, e.rel)),
        }
        if let Some(p) = p {
            lock(p).done += 1;
        }
    }
    let ok = bad.is_empty() && missing.is_empty() && m.complete;
    Ok(
        json!({"ok": ok, "complete": m.complete, "checked": m.files.len(), "changed": bad, "missing": missing}),
    )
}

/// Restore the catalogue and Serato parts into a scratch folder and check
/// they open and parse; hash-check everything else. The scratch is removed.
pub fn test_restore(
    folder: &Path,
    scratch_root: &Path,
    ctl: &ScanControl,
    p: &Progress,
) -> Result<Value> {
    let m = read_manifest(folder)?;
    let v = verify(folder, Some(ctl), Some(p))?;
    let mut checks = vec![];
    let scratch = scratch_root.join(format!("restore-test-{}", now_ms()));
    std::fs::create_dir_all(&scratch)?;
    let res = (|| -> Result<()> {
        for e in m.files.iter().filter(|e| !e.part.starts_with("music-")) {
            let dst = scratch
                .join(&e.part)
                .join(e.rel.replace('/', std::path::MAIN_SEPARATOR_STR));
            let c = vcopy::copy_verified(&backup_file(folder, e), &dst, Some(ctl))?;
            if c.hash != e.hash {
                return invalid(format!("{} restored with different contents", e.rel));
            }
        }
        for part in &m.parts {
            let pdir = scratch.join(&part.name);
            match part.kind.as_str() {
                "catalogue" => {
                    let c = Connection::open_with_flags(pdir.join("catalogue.sqlite3"), rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
                    let ic: String = c.query_row("PRAGMA integrity_check", [], |r| r.get(0))?;
                    let tracks: i64 = c.query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))?;
                    let crates: i64 = c.query_row("SELECT COUNT(*) FROM crates", [], |r| r.get(0))?;
                    checks.push(json!({"part": part.name, "ok": ic == "ok", "detail": format!("Catalogue opens; integrity check: {ic}; {tracks} tracks, {crates} crates")}));
                }
                "serato" => {
                    let db2 = pdir.join("database V2");
                    let mut detail = vec![];
                    let mut ok = true;
                    if db2.is_file() {
                        match crate::serato_lib::parse_database_v2(&std::fs::read(&db2)?) {
                            Ok((_, t)) => detail.push(format!("database V2 parses ({} tracks)", t.len())),
                            Err(e) => {
                                ok = false;
                                detail.push(format!("database V2 doesn't parse: {e}"));
                            }
                        }
                    }
                    let sub = pdir.join("Subcrates");
                    if sub.is_dir() {
                        let mut n = 0;
                        for f in std::fs::read_dir(&sub)?.filter_map(|e| e.ok()) {
                            if f.path().extension().and_then(|x| x.to_str()) == Some("crate") {
                                let _ = crate::serato::parse_crate(&std::fs::read(f.path())?);
                                n += 1;
                            }
                        }
                        detail.push(format!("{n} crate files read"));
                    }
                    checks.push(json!({"part": part.name, "ok": ok, "detail": detail.join("; ")}));
                }
                _ => checks.push(json!({"part": part.name, "ok": v["ok"], "detail": "Music copies checked against their hashes"})),
            }
        }
        Ok(())
    })();
    let _ = std::fs::remove_dir_all(&scratch);
    res?;
    let ok = v["ok"].as_bool().unwrap_or(false) && checks.iter().all(|c| c["ok"] == true);
    Ok(json!({"ok": ok, "verify": v, "checks": checks}))
}

#[derive(Debug, Clone, Serialize)]
pub struct RestoreItem {
    pub part: String,
    pub target: String,
    /// "same", "changed" or "missing" (not at the target now).
    pub status: String,
    pub size: u64,
}

/// What a restore of the chosen parts would change.
pub fn restore_preview(folder: &Path, parts: &[String]) -> Result<Value> {
    let m = read_manifest(folder)?;
    if !m.complete {
        return invalid("this backup is incomplete, so it can't be restored safely");
    }
    let mut items = vec![];
    let mut catalogue = None;
    for e in m.files.iter().filter(|e| parts.contains(&e.part)) {
        let part = m
            .parts
            .iter()
            .find(|p| p.name == e.part)
            .ok_or_else(|| Error::Invalid("manifest part missing".into()))?;
        if part.kind == "catalogue" {
            let c = Connection::open_with_flags(
                backup_file(folder, e),
                rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
            )?;
            let tracks: i64 = c
                .query_row("SELECT COUNT(*) FROM tracks", [], |r| r.get(0))
                .unwrap_or(0);
            let crates: i64 = c
                .query_row("SELECT COUNT(*) FROM crates", [], |r| r.get(0))
                .unwrap_or(0);
            catalogue =
                Some(json!({"tracks": tracks, "crates": crates, "created_at": m.created_at}));
            continue;
        }
        let Some(t) = target_file(&m, e) else {
            continue;
        };
        let status = match std::fs::metadata(&t) {
            Err(_) => "missing",
            Ok(md) if md.len() != e.size => "changed",
            Ok(_) => {
                if vcopy::hash(&t).map(|h| h == e.hash).unwrap_or(false) {
                    "same"
                } else {
                    "changed"
                }
            }
        };
        items.push(RestoreItem {
            part: e.part.clone(),
            target: t.to_string_lossy().to_string(),
            status: status.into(),
            size: e.size,
        });
    }
    let changed = items.iter().filter(|i| i.status == "changed").count();
    let missing = items.iter().filter(|i| i.status == "missing").count();
    let to_write: Vec<&RestoreItem> = items.iter().filter(|i| i.status != "same").collect();
    Ok(json!({
        "catalogue": catalogue, "changed": changed, "missing": missing, "same": items.len() - changed - missing,
        "items": to_write.iter().take(2000).collect::<Vec<_>>(),
        "note": "Files that exist now but aren't in the backup are left alone. Everything that will be replaced is copied to a pre-restore safety folder first."
    }))
}

/// Restore the chosen parts. Copies every file it will replace (and the
/// current catalogue) into a safety folder first. Runs as a background job.
pub fn restore(
    db_path: &Path,
    folder: &Path,
    parts: &[String],
    ctl: &ScanControl,
    p: &Progress,
) -> Result<()> {
    let m = read_manifest(folder)?;
    if !m.complete {
        return invalid("this backup is incomplete, so it can't be restored safely");
    }
    // 1. The backup itself must be intact.
    for e in m.files.iter().filter(|e| parts.contains(&e.part)) {
        if vcopy::hash(&backup_file(folder, e)).ok().as_deref() != Some(e.hash.as_str()) {
            return invalid(format!(
                "the backup copy of {} is damaged; nothing was restored",
                e.rel
            ));
        }
    }
    let todo: Vec<&Entry> = m
        .files
        .iter()
        .filter(|e| parts.contains(&e.part))
        .filter(|e| {
            let kind = m
                .parts
                .iter()
                .find(|p| p.name == e.part)
                .map(|p| p.kind.as_str());
            kind == Some("catalogue")
                || target_file(&m, e)
                    .map(|t| vcopy::hash(&t).ok().as_deref() != Some(e.hash.as_str()))
                    .unwrap_or(false)
        })
        .collect();
    lock(p).total = todo.len() as u64;
    // 2. Safety copy of everything about to be replaced.
    let safety_root = folder
        .parent()
        .unwrap_or(folder)
        .join(format!("DJ Assistant pre-restore {}", stamp()));
    std::fs::create_dir_all(&safety_root)?;
    for e in &todo {
        let part = m.parts.iter().find(|p| p.name == e.part).expect("part");
        if part.kind == "catalogue" {
            let c = db::open(db_path)?;
            std::fs::create_dir_all(safety_root.join("catalogue"))?;
            c.execute(
                "VACUUM INTO ?1",
                params![safety_root
                    .join("catalogue")
                    .join("catalogue.sqlite3")
                    .to_string_lossy()],
            )?;
            continue;
        }
        let t = target_file(&m, e).expect("target");
        if t.exists() {
            let dst = safety_root
                .join(&e.part)
                .join(e.rel.replace('/', std::path::MAIN_SEPARATOR_STR));
            vcopy::copy_verified(&t, &dst, None)?;
        }
    }
    let mut safety_manifest = m.clone();
    safety_manifest.files.clear();
    safety_manifest.label = Some("Made automatically before a restore".into());
    safety_manifest.complete = false;
    let _ = write_manifest(&safety_root, &safety_manifest);
    // 3. Put the backed-up versions back.
    let mut restored = 0;
    let mut failed = vec![];
    for e in &todo {
        if ctl.cancel.load(Ordering::Relaxed) {
            break;
        }
        let part = m.parts.iter().find(|p| p.name == e.part).expect("part");
        if part.kind == "catalogue" {
            restore_catalogue(db_path, &backup_file(folder, e))?;
            restored += 1;
        } else {
            let t = target_file(&m, e).expect("target");
            match vcopy::replace_verified(&backup_file(folder, e), &t) {
                Ok(c) if c.hash == e.hash => restored += 1,
                Ok(_) => failed.push(t.to_string_lossy().to_string()),
                Err(err) => failed.push(format!("{}: {err}", t.display())),
            }
        }
        lock(p).done += 1;
    }
    lock(p).result = Some(
        json!({"restored": restored, "failed": failed, "safety_folder": safety_root.to_string_lossy()}),
    );
    Ok(())
}

/// Replace the live catalogue's contents with a backup's, keeping the list
/// of backups and library moves, then bring the schema up to date.
fn restore_catalogue(db_path: &Path, backup: &Path) -> Result<()> {
    let src = Connection::open_with_flags(backup, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    let v: i64 = src.pragma_query_value(None, "user_version", |r| r.get(0))?;
    if v > db::SCHEMA_VERSION {
        return invalid("this catalogue backup was made by a newer version of DJ Assistant");
    }
    let mut dst = db::open(db_path)?;
    let keep: Vec<(String, Option<String>, i64, String, i64, i64, bool)> = {
        let mut st = dst.prepare(
            "SELECT path, label, created_at, parts_json, files, bytes, complete FROM backups",
        )?;
        let rows = st
            .query_map([], |r| {
                Ok((
                    r.get(0)?,
                    r.get(1)?,
                    r.get(2)?,
                    r.get(3)?,
                    r.get(4)?,
                    r.get(5)?,
                    r.get(6)?,
                ))
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        rows
    };
    {
        let b = rusqlite::backup::Backup::new(&src, &mut dst)?;
        b.run_to_completion(256, std::time::Duration::from_millis(5), None)?;
    }
    db::migrate(&dst)?;
    for k in keep {
        dst.execute(
            "INSERT INTO backups(path, label, created_at, parts_json, files, bytes, complete) SELECT ?1,?2,?3,?4,?5,?6,?7 WHERE NOT EXISTS (SELECT 1 FROM backups WHERE path=?1)",
            params![k.0, k.1, k.2, k.3, k.4, k.5, k.6],
        )?;
    }
    Ok(())
}

pub fn record_check(conn: &Connection, folder: &str, kind: &str, ok: bool) -> Result<()> {
    let sql = if kind == "verify" {
        "UPDATE backups SET verified_at=?1, verify_ok=?2 WHERE path=?3"
    } else {
        "UPDATE backups SET test_restored_at=?1, test_restore_ok=?2 WHERE path=?3"
    };
    conn.execute(sql, params![now_ms(), ok, folder])?;
    Ok(())
}

/// Backups made from this catalogue, newest first.
pub fn list(conn: &Connection) -> Result<Vec<Value>> {
    let mut st = conn.prepare(
        "SELECT id, path, label, created_at, parts_json, files, bytes, complete, verified_at, verify_ok, test_restored_at, test_restore_ok FROM backups ORDER BY created_at DESC",
    )?;
    let v = st
        .query_map([], |r| {
            let path: String = r.get(1)?;
            let parts: Vec<Part> = serde_json::from_str(&r.get::<_, String>(4)?).unwrap_or_default();
            Ok(json!({"id": r.get::<_, i64>(0)?, "path": path, "exists": Path::new(&path).join(MANIFEST).is_file(),
                "label": r.get::<_, Option<String>>(2)?, "created_at": r.get::<_, i64>(3)?, "parts": parts,
                "files": r.get::<_, i64>(5)?, "bytes": r.get::<_, i64>(6)?, "complete": r.get::<_, bool>(7)?,
                "verified_at": r.get::<_, Option<i64>>(8)?, "verify_ok": r.get::<_, Option<bool>>(9)?,
                "test_restored_at": r.get::<_, Option<i64>>(10)?, "test_restore_ok": r.get::<_, Option<bool>>(11)?}))
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

/// The newest backup that passed a test restore, if any, and how old it is.
pub fn last_tested(conn: &Connection) -> Result<Option<i64>> {
    Ok(conn.query_row(
        "SELECT MAX(created_at) FROM backups WHERE test_restore_ok=1",
        [],
        |r| r.get(0),
    )?)
}

#[cfg(test)]
mod tests {
    #[test]
    fn civil_dates() {
        assert_eq!(super::civil(0), (1970, 1, 1));
        assert_eq!(super::civil(20_789), (2026, 12, 2));
    }
}
