//! New music intake: review new tracks in a folder (downloads, a promo
//! pack), copy the ones you tick into your chosen library folder using a
//! folder pattern, scan them in and add them to a crate.
//!
//! * The source files are only read; they're copied, never moved or deleted.
//! * Tracks already in the library (identical contents) are flagged and
//!   unticked by default.
//! * Copies never overwrite: a name already taken blocks that item.
//! * Needs "Allow file changes" (Settings) because it adds files to a library
//!   folder, and every run is previewed and approved.
use crate::crates::{self, CrateInput};
use crate::error::{invalid, Error, Result};
use crate::jobs::{lock, Progress};
use crate::metadata::{classify_extension, read_audio_meta, ExtKind};
use crate::organize::{render, sanitize};
use crate::paths;
use crate::scanner::{ScanControl, ScanProgress};
use crate::vcopy;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Item {
    pub from: String,
    pub to: String,
    pub artist: Option<String>,
    pub title: Option<String>,
    pub genre: Option<String>,
    pub bpm: Option<f64>,
    pub size: u64,
    /// "ready", "owned" (identical file already in the library) or "blocked".
    pub status: String,
    pub note: Option<String>,
    pub owned_track_id: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Plan {
    pub source: String,
    pub root_id: i64,
    pub root_path: String,
    pub template: String,
    pub crate_name: Option<String>,
    pub items: Vec<Item>,
}

pub const TOKENS: &[&str] = &["artist", "genre", "album", "year", "label"];

fn check_template(t: &str) -> Result<()> {
    let mut rest = t;
    while let Some(i) = rest.find('{') {
        let j = rest[i..]
            .find('}')
            .ok_or_else(|| Error::Invalid("the folder pattern has an unclosed {".into()))?;
        let key = &rest[i + 1..i + j];
        if !TOKENS.contains(&key) {
            return invalid(format!(
                "unknown field {{{key}}}; use {}",
                TOKENS
                    .iter()
                    .map(|k| format!("{{{k}}}"))
                    .collect::<Vec<_>>()
                    .join(", ")
            ));
        }
        rest = &rest[i + j + 1..];
    }
    if t.len() > 200 || t.contains("..") {
        return invalid("that folder pattern can't be used");
    }
    Ok(())
}

/// Preview the intake of `source` into library folder `root_id`.
pub fn plan(
    conn: &Connection,
    source: &str,
    root_id: i64,
    template: &str,
    crate_name: Option<String>,
) -> Result<Plan> {
    check_template(template)?;
    let src = PathBuf::from(source);
    if !src.is_dir() {
        return invalid("choose the folder with the new music");
    }
    let root_path: String = conn
        .query_row(
            "SELECT path FROM library_roots WHERE id=?1",
            params![root_id],
            |r| r.get(0),
        )
        .optional()?
        .ok_or_else(|| Error::NotFound("music folder".into()))?;
    if !Path::new(&root_path).is_dir() {
        return invalid("that library folder is offline");
    }
    let sk = paths::path_key(&src).unwrap_or_default();
    let rk = paths::path_key(Path::new(&root_path)).unwrap_or_default();
    if paths::key_is_within(&sk, &rk) {
        return invalid("the new music is already inside that library folder; just scan it");
    }
    // Library files by size, to find identical copies.
    let mut by_size: HashMap<i64, Vec<(i64, String, Option<String>)>> = HashMap::new();
    {
        let mut st = conn.prepare(
            "SELECT id, path, content_hash, file_size FROM tracks WHERE presence='present'",
        )?;
        for r in st.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, Option<String>>(2)?,
                r.get::<_, i64>(3)?,
            ))
        })? {
            let (id, p, h, s) = r?;
            by_size.entry(s).or_default().push((id, p, h));
        }
    }
    let mut items = vec![];
    let mut taken: HashMap<String, usize> = HashMap::new();
    for e in walkdir::WalkDir::new(&src)
        .follow_links(false)
        .into_iter()
        .filter_map(|e| e.ok())
    {
        if !e.file_type().is_file() {
            continue;
        }
        let ext = e
            .path()
            .extension()
            .and_then(|x| x.to_str())
            .unwrap_or("")
            .to_lowercase();
        if !matches!(classify_extension(&ext), ExtKind::Supported) {
            continue;
        }
        if items.len() >= 5000 {
            break;
        }
        let size = e.metadata().map(|m| m.len()).unwrap_or(0);
        let meta = read_audio_meta(e.path()).ok();
        let mut fields: HashMap<&'static str, String> = HashMap::new();
        let get = |v: Option<String>, unknown: &str| {
            sanitize(
                v.as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or(unknown),
            )
        };
        let m = meta.clone().unwrap_or_default();
        fields.insert(
            "artist",
            get(
                m.album_artist.clone().or(m.artist.clone()),
                "Unknown Artist",
            ),
        );
        fields.insert("genre", get(m.genre.clone(), "Unknown Genre"));
        fields.insert("album", get(m.album.clone(), "Unknown Album"));
        fields.insert(
            "year",
            m.year
                .map(|y| y.to_string())
                .unwrap_or_else(|| "Unknown Year".into()),
        );
        fields.insert("label", get(m.label.clone(), "Unknown Label"));
        let folder = render(template, &fields).map_err(Error::Invalid)?;
        let mut dest = PathBuf::from(&root_path);
        for seg in folder
            .split(['/', '\\'])
            .map(sanitize)
            .filter(|s| !s.is_empty())
        {
            dest.push(seg);
        }
        let name = sanitize(&e.file_name().to_string_lossy());
        dest.push(&name);
        let to = dest.to_string_lossy().to_string();
        let mut status = "ready".to_string();
        let mut note = None;
        let mut owned = None;
        if let Some(cands) = by_size.get(&(size as i64)) {
            if let Ok(h) = vcopy::hash(e.path()) {
                for (id, p, ch) in cands {
                    let other = match ch {
                        Some(x) => Some(x.clone()),
                        None => vcopy::hash(Path::new(p)).ok(),
                    };
                    if other.as_deref() == Some(h.as_str()) {
                        status = "owned".into();
                        note = Some(format!("Identical to {p}"));
                        owned = Some(*id);
                        break;
                    }
                }
            }
        }
        if status == "ready" && dest.exists() {
            status = "blocked".into();
            note = Some("A file with this name is already there".into());
        }
        if meta.is_none() && status == "ready" {
            note = Some("Couldn't read this file's tags; it may be damaged".into());
        }
        *taken.entry(paths::path_key_with(&to, true)).or_default() += 1;
        items.push(Item {
            from: e.path().to_string_lossy().to_string(),
            to,
            artist: m.artist,
            title: m.title,
            genre: m.genre,
            bpm: m.bpm,
            size,
            status,
            note,
            owned_track_id: owned,
        });
    }
    for it in items.iter_mut() {
        if it.status == "ready"
            && taken
                .get(&paths::path_key_with(&it.to, true))
                .copied()
                .unwrap_or(0)
                > 1
        {
            it.status = "blocked".into();
            it.note = Some("Another new file would get the same name".into());
        }
    }
    Ok(Plan {
        source: source.into(),
        root_id,
        root_path,
        template: template.into(),
        crate_name: crate_name.filter(|c| !c.trim().is_empty()),
        items,
    })
}

/// Copy the chosen items, scan them in and add them to the crate.
pub fn run(
    db_path: &Path,
    plan: &Plan,
    chosen: &[String],
    ctl: &ScanControl,
    p: &Progress,
) -> Result<()> {
    let todo: Vec<&Item> = plan
        .items
        .iter()
        .filter(|i| i.status == "ready" && chosen.contains(&i.from))
        .collect();
    if todo.is_empty() {
        return invalid("tick at least one new track");
    }
    lock(p).total = todo.len() as u64;
    let mut copied = vec![];
    let mut failed = vec![];
    for it in &todo {
        if ctl.cancel.load(Ordering::Relaxed) {
            break;
        }
        match vcopy::copy_verified(Path::new(&it.from), Path::new(&it.to), Some(ctl)) {
            Ok(_) => copied.push(it.to.clone()),
            Err(e) => {
                failed.push(format!("{}: {e}", it.from));
                lock(p).errors += 1;
            }
        }
        lock(p).done += 1;
    }
    // Scan the library folder so the copies join the catalogue.
    let conn = crate::db::open(db_path)?;
    let sp = std::sync::Mutex::new(ScanProgress::default());
    crate::scanner::run_scan_with_conn(&conn, Some(vec![plan.root_id]), ctl, &sp)?;
    let mut ids = vec![];
    for to in &copied {
        let id: Option<i64> = conn
            .query_row(
                "SELECT id FROM tracks WHERE path_key=?1",
                params![paths::path_key_with(to, paths::CASE_INSENSITIVE)],
                |r| r.get(0),
            )
            .optional()?;
        ids.extend(id);
    }
    let mut crate_id = None;
    if let (Some(name), false) = (&plan.crate_name, ids.is_empty()) {
        let existing: Option<i64> = conn
            .query_row(
                "SELECT id FROM crates WHERE name=?1 AND parent_id IS NULL AND kind='manual'",
                params![name],
                |r| r.get(0),
            )
            .optional()?;
        let id = match existing {
            Some(id) => id,
            None => {
                crates::create(
                    &conn,
                    &CrateInput {
                        name: name.clone(),
                        kind: "manual".into(),
                        color: None,
                        category: Some("Intake".into()),
                        parent_id: None,
                        rules: None,
                    },
                )?
                .id
            }
        };
        crates::add_tracks(&conn, id, &ids)?;
        crate_id = Some(id);
    }
    lock(p).result = Some(
        json!({"copied": copied.len(), "added": ids.len(), "crate_id": crate_id, "failed": failed.iter().take(20).collect::<Vec<_>>(),
        "note": "The originals were left where they were."}),
    );
    Ok(())
}
