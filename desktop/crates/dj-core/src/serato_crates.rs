//! Serato DJ's own crates and library, read and changed in place, as 2.x did
//! (`serato_library.dart`, `serato_backup.dart`, `serato_guard.dart`,
//! `serato_database.dart`):
//!
//! * `_Serato_/Subcrates/*.crate`: one file per crate; a sub-crate is named
//!   `Parent%%Child.crate`. Each lists its tracks as paths relative to the
//!   root of the drive the `_Serato_` folder is on.
//! * `_Serato_/database V2`: Serato's library.
//!
//! Every change is refused while Serato DJ is open (or when that can't be
//! told), and a ZIP of the crates and library is saved first (the newest 20
//! are kept). Files are rewritten through a temporary file and a rename.
use crate::error::{Error, Result};
use crate::paths::path_key;
use rusqlite::Connection;
use serde::Serialize;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU8, Ordering};

const MAX_FILE: u64 = 256 * 1024 * 1024;

fn no<T>(m: impl Into<String>) -> Result<T> {
    Err(Error::Invalid(m.into()))
}

// ------------------------------------------------------------------ binary

fn u32be(b: &[u8], o: usize) -> usize {
    ((b[o] as usize) << 24) | ((b[o + 1] as usize) << 16) | ((b[o + 2] as usize) << 8) | b[o + 3] as usize
}

fn utf16be(b: &[u8]) -> String {
    let units: Vec<u16> = b.chunks_exact(2).map(|c| u16::from_be_bytes([c[0], c[1]])).collect();
    String::from_utf16_lossy(&units).trim_end_matches('\0').to_string()
}

fn to_u16be(s: &str) -> Vec<u8> {
    s.encode_utf16().flat_map(|u| u.to_be_bytes()).collect()
}

fn chunk(tag: &str, data: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(8 + data.len());
    v.extend_from_slice(&tag.as_bytes()[..4]);
    v.extend_from_slice(&(data.len() as u32).to_be_bytes());
    v.extend_from_slice(data);
    v
}

/// Top-level chunks (tag, data). Malformed data ends the list.
pub fn chunks(b: &[u8]) -> Vec<(String, &[u8])> {
    let mut out = vec![];
    let mut i = 0;
    while i + 8 <= b.len() {
        let tag = String::from_utf8_lossy(&b[i..i + 4]).to_string();
        let len = u32be(b, i + 4);
        let (start, end) = (i + 8, i + 8 + len);
        if end > b.len() {
            break;
        }
        out.push((tag, &b[start..end]));
        i = end;
    }
    out
}

/// Chunks that must parse from start to end, or the file is refused.
fn strict<'a>(b: &'a [u8], what: &str) -> Result<Vec<(String, &'a [u8])>> {
    let mut out = vec![];
    let mut i = 0;
    while i < b.len() {
        if i + 8 > b.len() {
            return no(format!("Serato's {what} looks damaged, so it was left unchanged."));
        }
        let len = u32be(b, i + 4);
        let end = i + 8 + len;
        if end > b.len() {
            return no(format!("Serato's {what} looks damaged, so it was left unchanged."));
        }
        out.push((String::from_utf8_lossy(&b[i..i + 4]).to_string(), &b[i + 8..end]));
        i = end;
    }
    Ok(out)
}

/// The tracks of a crate file, in order.
pub fn crate_tracks(bytes: &[u8]) -> Vec<String> {
    let mut out = vec![];
    for (tag, data) in chunks(bytes) {
        if tag != "otrk" {
            continue;
        }
        for (t, d) in chunks(data) {
            if t == "ptrk" {
                let s = utf16be(d);
                if !s.is_empty() {
                    out.push(s);
                }
            }
        }
    }
    out
}

/// A crate file listing `paths`. With `previous`, its header, columns and
/// sort order are kept and only the track list is replaced.
pub fn crate_bytes(paths: &[String], previous: Option<&[u8]>) -> Vec<u8> {
    let mut head = vec![];
    if let Some(prev) = previous {
        for (tag, data) in chunks(prev) {
            if tag != "otrk" {
                head.extend(chunk(&tag, data));
            }
        }
    }
    if head.is_empty() {
        head.extend(chunk("vrsn", &to_u16be("1.0/Serato ScratchLive Crate")));
        let mut osrt = chunk("tvcn", &to_u16be("song"));
        osrt.extend(chunk("brev", &[0]));
        head.extend(chunk("osrt", &osrt));
        for col in ["song", "artist", "bpm", "key", "length", "genre"] {
            let mut c = chunk("tvcn", &to_u16be(col));
            c.extend(chunk("tvcw", &to_u16be("0")));
            head.extend(chunk("ovct", &c));
        }
    }
    for p in paths {
        head.extend(chunk("otrk", &chunk("ptrk", &to_u16be(p))));
    }
    head
}

/// Characters a Windows file name can't hold become "_"; "%%" is reserved.
pub fn crate_file_name(part: &str) -> String {
    let s = part.replace("%%", "%");
    s.chars()
        .map(|c| if "\\/:*?\"<>|".contains(c) || (c as u32) < 0x20 { '_' } else { c })
        .collect::<String>()
        .trim()
        .to_string()
}

/// Serato's text fields in database V2.
pub const DB_FIELDS: &[(&str, &str)] = &[
    ("bpm", "tbpm"),
    ("key", "tkey"),
    ("genre", "tgen"),
    ("year", "ttyr"),
    ("grouping", "tgrp"),
    ("comment", "tcom"),
    ("label", "tlbl"),
    ("album", "talb"),
];

fn db_tag(field: &str) -> Option<&'static str> {
    DB_FIELDS.iter().find(|(f, _)| *f == field).map(|(_, t)| *t)
}

/// Applies `changes` (Serato path → field → text) to database V2 bytes.
/// Only text fields of tracks already listed change; everything else is
/// copied byte for byte. Returns (bytes, tracks changed, fields changed).
pub fn update_database_bytes(bytes: &[u8], changes: &HashMap<String, BTreeMap<String, String>>) -> Result<(Vec<u8>, usize, usize)> {
    let want: HashMap<String, &BTreeMap<String, String>> = changes.iter().map(|(k, v)| (k.to_lowercase(), v)).collect();
    for f in changes.values().flat_map(|m| m.keys()) {
        if db_tag(f).is_none() {
            return no(format!("Serato has no field \"{f}\""));
        }
    }
    let what = "library (database V2)";
    let top = strict(bytes, what)?;
    let mut out = vec![];
    let (mut tracks, mut fields) = (0, 0);
    let path_of = |data: &[u8]| -> Result<Option<String>> {
        Ok(strict(data, what)?.into_iter().find(|(t, _)| t == "pfil").map(|(_, d)| utf16be(d)))
    };
    for (tag, data) in &top {
        if tag != "otrk" {
            out.extend(chunk(tag, data));
            continue;
        }
        let inner = strict(data, what)?;
        let path = inner.iter().find(|(t, _)| t == "pfil").map(|(_, d)| utf16be(d));
        let edit = path.and_then(|p| want.get(&p.to_lowercase()).copied());
        let Some(edit) = edit.filter(|e| !e.is_empty()) else {
            out.extend(chunk(tag, data));
            continue;
        };
        let mut pending: BTreeMap<&str, &String> = edit.iter().map(|(k, v)| (db_tag(k).unwrap(), v)).collect();
        let mut track = vec![];
        let mut changed = 0;
        for (t, d) in &inner {
            match pending.remove(t.as_str()) {
                Some(v) if utf16be(d) != *v => {
                    track.extend(chunk(t, &to_u16be(v)));
                    changed += 1;
                }
                _ => track.extend(chunk(t, d)),
            }
        }
        for (t, v) in pending {
            if v.is_empty() {
                continue;
            }
            track.extend(chunk(t, &to_u16be(v)));
            changed += 1;
        }
        if changed == 0 {
            out.extend(chunk(tag, data));
            continue;
        }
        out.extend(chunk("otrk", &track));
        tracks += 1;
        fields += changed;
    }
    if fields == 0 {
        return Ok((bytes.to_vec(), 0, 0));
    }
    // read it back: same tracks in the same order, or nothing is written
    let mut before = vec![];
    for (t, d) in &top {
        if t == "otrk" {
            before.push(path_of(d)?);
        }
    }
    let mut after = vec![];
    for (t, d) in strict(&out, "updated library")? {
        if t == "otrk" {
            after.push(path_of(d)?);
        }
    }
    if before != after {
        return no("The updated Serato library didn't check out, so it was not saved.");
    }
    Ok((out, tracks, fields))
}

/// Serato's database V2: path → (BPM, Camelot key).
pub fn parse_database(bytes: &[u8]) -> HashMap<String, (Option<f64>, Option<String>)> {
    let mut out = HashMap::new();
    for (tag, data) in chunks(bytes) {
        if tag != "otrk" {
            continue;
        }
        let (mut path, mut bpm, mut key) = (None, None, None);
        for (t, d) in chunks(data) {
            match t.as_str() {
                "pfil" => path = Some(utf16be(d)),
                "tbpm" => bpm = Some(utf16be(d)),
                "tkey" => key = Some(utf16be(d)),
                _ => {}
            }
        }
        let Some(path) = path.filter(|p| !p.is_empty()) else { continue };
        let b = bpm.and_then(|b| b.trim().parse::<f64>().ok()).filter(|b| *b > 0.0);
        let k = key.filter(|k| !k.trim().is_empty()).and_then(|k| crate::analysis::normalize_key(&k));
        if b.is_none() && k.is_none() {
            continue;
        }
        out.insert(path, (b, k));
    }
    out
}

// ------------------------------------------------------------------ guard

/// Test override for the "is Serato open?" check: 0 = really check,
/// 1 = closed, 2 = open.
pub static RUNNING_OVERRIDE: AtomicU8 = AtomicU8::new(0);

const UNKNOWN: &str = "Couldn't check whether Serato DJ is open, so nothing was changed. Close Serato DJ and try again.";

/// Is Serato DJ Pro or Lite open? Strict: when the process list can't be
/// read, every write is refused.
pub fn serato_running() -> Result<bool> {
    match RUNNING_OVERRIDE.load(Ordering::Relaxed) {
        1 => return Ok(false),
        2 => return Ok(true),
        _ => {}
    }
    let out = if cfg!(windows) {
        let mut c = std::process::Command::new("tasklist");
        c.args(["/FO", "CSV", "/NH"]);
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            c.creation_flags(0x0800_0000);
        }
        c.output()
    } else if cfg!(target_os = "macos") {
        std::process::Command::new("ps").args(["-axco", "comm"]).output()
    } else {
        // Serato DJ only runs on Windows and macOS.
        return Ok(false);
    };
    match out {
        Ok(o) if o.status.success() => Ok(in_process_list(&String::from_utf8_lossy(&o.stdout))),
        _ => no(UNKNOWN),
    }
}

/// Whether a process listing shows Serato DJ Pro, Lite, Intro or Serato DJ.
pub fn in_process_list(listing: &str) -> bool {
    for raw in listing.lines() {
        let mut name = raw.trim().to_string();
        if let Some(rest) = name.strip_prefix('"') {
            name = match rest.find('"') {
                Some(e) => rest[..e].to_string(),
                None => rest.to_string(),
            };
        }
        let mut name = name.to_lowercase();
        if name.ends_with(".exe") {
            name.truncate(name.len() - 4);
        }
        let base = name.rsplit(['\\', '/']).next().unwrap_or("");
        if ["serato dj pro", "serato dj lite", "serato dj", "serato dj intro"].contains(&base) {
            return true;
        }
    }
    false
}

// ---------------------------------------------------------------- backups

#[derive(Debug, Clone, Serialize)]
pub struct Backup {
    pub file: String,
    /// Milliseconds since the epoch.
    pub at: i64,
    pub bytes: u64,
    pub source: String,
    pub reason: String,
}

const MANIFEST: &str = "dj-assistant-backup.txt";
const DB_NAME: &str = "database V2";

pub struct Backups {
    pub dir: PathBuf,
    pub keep: usize,
}

fn stamp(ms: i64) -> String {
    // UTC yyyymmdd-hhmmss-mmm, enough to order and to be unique
    let secs = ms.div_euclid(1000);
    let (y, mo, d) = civil(secs.div_euclid(86_400));
    let s = secs.rem_euclid(86_400);
    format!("{y:04}{mo:02}{d:02}-{:02}{:02}{:02}-{:03}", s / 3600, s / 60 % 60, s % 60, ms.rem_euclid(1000))
}

fn civil(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

fn atomic(path: &Path, bytes: &[u8]) -> Result<()> {
    let tmp = PathBuf::from(format!("{}.djassistant-tmp", path.display()));
    {
        let mut f = std::fs::File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
    }
    std::fs::rename(&tmp, path)?;
    Ok(())
}

fn is_crate(p: &Path) -> bool {
    p.extension().and_then(|e| e.to_str()).map(|e| e.eq_ignore_ascii_case("crate")).unwrap_or(false)
}

impl Backups {
    pub fn new(dir: PathBuf) -> Self {
        Backups { dir, keep: 20 }
    }

    /// Zips the crates and library of `serato_dir`.
    pub fn create(&self, serato_dir: &Path, reason: &str) -> Result<Backup> {
        std::fs::create_dir_all(&self.dir)?;
        let at = crate::db::now_ms();
        let st = stamp(at);
        let mut file = self.dir.join(format!("serato-{st}.zip"));
        let mut i = 2;
        while file.exists() {
            file = self.dir.join(format!("serato-{st}-{i}.zip"));
            i += 1;
        }
        let part = PathBuf::from(format!("{}.part", file.display()));
        {
            let f = std::fs::File::create(&part)?;
            let mut zw = zip::ZipWriter::new(f);
            let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
            let zerr = |e: zip::result::ZipError| Error::Io(std::io::Error::other(e.to_string()));
            let sub = serato_dir.join("Subcrates");
            if let Ok(rd) = std::fs::read_dir(&sub) {
                let mut names: Vec<PathBuf> = rd.flatten().map(|e| e.path()).filter(|p| p.is_file() && is_crate(p)).collect();
                names.sort();
                for p in names {
                    let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("").to_string();
                    zw.start_file(format!("Subcrates/{name}"), opts).map_err(zerr)?;
                    zw.write_all(&std::fs::read(&p)?)?;
                }
            }
            let db = serato_dir.join(DB_NAME);
            if db.is_file() {
                zw.start_file(DB_NAME, opts).map_err(zerr)?;
                zw.write_all(&std::fs::read(&db)?)?;
            }
            let source = std::path::absolute(serato_dir).unwrap_or_else(|_| serato_dir.to_path_buf());
            zw.start_file(MANIFEST, opts).map_err(zerr)?;
            zw.write_all(format!("source={}\nat_ms={at}\nreason={}\n", source.display(), reason.replace('\n', " ")).as_bytes())?;
            zw.finish().map_err(zerr)?.sync_all()?;
        }
        std::fs::rename(&part, &file)?;
        self.prune();
        let bytes = std::fs::metadata(&file).map(|m| m.len()).unwrap_or(0);
        Ok(Backup {
            file: file.to_string_lossy().into(),
            at,
            bytes,
            source: std::path::absolute(serato_dir).unwrap_or_else(|_| serato_dir.to_path_buf()).to_string_lossy().into(),
            reason: reason.into(),
        })
    }

    fn read(p: &Path) -> Option<Backup> {
        let f = std::fs::File::open(p).ok()?;
        let mut z = zip::ZipArchive::new(f).ok()?;
        let mut text = String::new();
        z.by_name(MANIFEST).ok()?.read_to_string(&mut text).ok()?;
        let mut fields = HashMap::new();
        for line in text.lines() {
            if let Some((k, v)) = line.split_once('=') {
                fields.insert(k.to_string(), v.to_string());
            }
        }
        let meta = std::fs::metadata(p).ok()?;
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        Some(Backup {
            file: p.to_string_lossy().into(),
            at: fields.get("at_ms").and_then(|v| v.parse().ok()).unwrap_or(mtime),
            bytes: meta.len(),
            source: fields.get("source").cloned().unwrap_or_default(),
            reason: fields.get("reason").cloned().unwrap_or_default(),
        })
    }

    /// Every backup, newest first. With `serato_dir`, only that folder's.
    pub fn list(&self, serato_dir: Option<&Path>) -> Vec<Backup> {
        let Ok(rd) = std::fs::read_dir(&self.dir) else { return vec![] };
        let want = serato_dir.and_then(path_key);
        let mut out: Vec<Backup> = rd
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.extension().and_then(|e| e.to_str()) == Some("zip"))
            .filter_map(|p| Self::read(&p))
            .filter(|b| want.as_ref().map(|w| path_key(Path::new(&b.source)).as_ref() == Some(w)).unwrap_or(true))
            .collect();
        out.sort_by(|a, b| b.at.cmp(&a.at).then(b.file.cmp(&a.file)));
        out
    }

    /// Deletes all but the newest `keep` backups.
    pub fn prune(&self) {
        for b in self.list(None).into_iter().skip(self.keep) {
            let _ = std::fs::remove_file(&b.file);
        }
    }

    /// Puts a backup's crates and library back into `serato_dir`: every crate
    /// there now is replaced by the backup's.
    fn restore_into(&self, file: &Path, serato_dir: &Path) -> Result<()> {
        // only files in our own backups folder can be restored
        let dir_key = path_key(&self.dir).unwrap_or_default();
        let parent = file.parent().and_then(path_key).unwrap_or_default();
        if parent != dir_key {
            return no("That isn't one of DJ Assistant's Serato backups.");
        }
        let f = std::fs::File::open(file)?;
        let mut z = zip::ZipArchive::new(f).map_err(|e| Error::Invalid(format!("The backup can't be read: {e}")))?;
        let mut crates: Vec<(String, Vec<u8>)> = vec![];
        let mut db: Option<Vec<u8>> = None;
        for i in 0..z.len() {
            let mut e = z.by_index(i).map_err(|e| Error::Invalid(format!("The backup can't be read: {e}")))?;
            if !e.is_file() || e.size() > MAX_FILE {
                continue;
            }
            let name = e.name().to_string();
            let mut buf = vec![];
            e.read_to_end(&mut buf)?;
            if name == DB_NAME {
                db = Some(buf);
            } else if let Some(n) = name.strip_prefix("Subcrates/") {
                if n.to_lowercase().ends_with(".crate") && !n.contains('/') && !n.contains('\\') && !n.contains("..") && !n.is_empty() {
                    crates.push((n.to_string(), buf));
                }
            }
        }
        let sub = serato_dir.join("Subcrates");
        std::fs::create_dir_all(&sub)?;
        for e in std::fs::read_dir(&sub)?.flatten() {
            let p = e.path();
            if p.is_file() && is_crate(&p) {
                std::fs::remove_file(&p)?;
            }
        }
        for (n, b) in crates {
            atomic(&sub.join(n), &b)?;
        }
        if let Some(b) = db {
            atomic(&serato_dir.join(DB_NAME), &b)?;
        }
        Ok(())
    }
}

// ---------------------------------------------------------------- library

#[derive(Debug, Clone, Serialize)]
pub struct SeratoCrate {
    /// Full name with "%%" between parent and child ("House%%Deep").
    pub name: String,
    pub file: String,
    /// Track paths as Serato stores them.
    pub paths: Vec<String>,
}

impl SeratoCrate {
    pub fn parts(&self) -> Vec<&str> {
        self.name.split("%%").collect()
    }
    pub fn label(&self) -> &str {
        self.name.rsplit("%%").next().unwrap_or(&self.name)
    }
    pub fn depth(&self) -> usize {
        self.name.matches("%%").count()
    }
}

pub struct SeratoLib {
    pub dir: PathBuf,
    pub backups: Option<Backups>,
    depth: std::cell::Cell<u32>,
}

/// The drive (or root) prefix of an absolute path: "C:\" or "/".
fn root_prefix(p: &Path) -> String {
    let mut s = PathBuf::new();
    for c in p.components() {
        match c {
            Component::Prefix(_) | Component::RootDir => s.push(c.as_os_str()),
            _ => break,
        }
    }
    s.to_string_lossy().into()
}

impl SeratoLib {
    pub fn new(dir: impl Into<PathBuf>, backups: Option<Backups>) -> Self {
        SeratoLib { dir: dir.into(), backups, depth: std::cell::Cell::new(0) }
    }

    pub fn subcrates(&self) -> PathBuf {
        self.dir.join("Subcrates")
    }
    pub fn database_path(&self) -> PathBuf {
        self.dir.join(DB_NAME)
    }
    fn abs_dir(&self) -> PathBuf {
        std::path::absolute(&self.dir).unwrap_or_else(|_| self.dir.clone())
    }
    /// The drive (or root) the crate paths are relative to.
    pub fn volume(&self) -> String {
        root_prefix(&self.abs_dir())
    }

    /// `_Serato_` folders on this computer: the one in the Music folder and
    /// one at the top of each drive.
    pub fn find(home: Option<&Path>) -> Vec<PathBuf> {
        let mut found: Vec<PathBuf> = vec![];
        let mut add = |d: PathBuf| {
            if d.is_dir() && !found.iter().any(|f| path_key(f) == path_key(&d)) {
                found.push(d);
            }
        };
        if let Some(h) = home {
            add(h.join("Music").join("_Serato_"));
        }
        if cfg!(windows) {
            for c in b'C'..=b'Z' {
                add(PathBuf::from(format!("{}:\\_Serato_", c as char)));
            }
        } else if cfg!(target_os = "macos") {
            if let Ok(rd) = std::fs::read_dir("/Volumes") {
                for v in rd.flatten() {
                    add(v.path().join("_Serato_"));
                }
            }
        }
        found
    }

    fn check(&self) -> Result<()> {
        let base = self.dir.file_name().and_then(|n| n.to_str()).unwrap_or("").to_lowercase();
        if base != "_serato_" {
            return no("Choose Serato's _Serato_ folder (in your Music folder, or at the top of an external drive).");
        }
        if !self.dir.is_dir() {
            return no("That _Serato_ folder doesn't exist.");
        }
        Ok(())
    }

    /// Every change goes through here: checked, refused while Serato is
    /// open, backed up first. Nested changes are checked and backed up once.
    fn change<T>(&self, reason: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
        if self.depth.get() > 0 {
            return f();
        }
        self.check()?;
        if serato_running()? {
            return no("Close Serato DJ first: it rewrites its crates and library when it quits, which would undo this change.");
        }
        if let Some(b) = &self.backups {
            b.create(&self.dir, reason)?;
        }
        self.depth.set(self.depth.get() + 1);
        let r = f();
        self.depth.set(self.depth.get() - 1);
        r
    }

    /// Runs several changes with one check and one backup.
    pub fn batch<T>(&self, reason: &str, f: impl FnOnce() -> Result<T>) -> Result<T> {
        self.change(reason, f)
    }

    fn file(&self, name: &str) -> PathBuf {
        self.subcrates().join(format!("{name}.crate"))
    }

    /// Every crate, parents before children (missing parents are added).
    pub fn crates(&self) -> Result<Vec<SeratoCrate>> {
        self.check()?;
        let mut out = vec![];
        if let Ok(rd) = std::fs::read_dir(self.subcrates()) {
            for e in rd.flatten() {
                let p = e.path();
                if !p.is_file() || !is_crate(&p) {
                    continue;
                }
                if e.metadata().map(|m| m.len() > MAX_FILE).unwrap_or(true) {
                    continue;
                }
                let name = p.file_stem().and_then(|s| s.to_str()).unwrap_or("").to_string();
                let paths = std::fs::read(&p).map(|b| crate_tracks(&b)).unwrap_or_default();
                out.push(SeratoCrate { name, file: p.to_string_lossy().into(), paths });
            }
        }
        let mut names: HashSet<String> = out.iter().map(|c| c.name.clone()).collect();
        let extra: Vec<SeratoCrate> = out
            .iter()
            .flat_map(|c| {
                let parts: Vec<String> = c.name.split("%%").map(String::from).collect();
                (1..parts.len()).map(move |i| parts[..i].join("%%"))
            })
            .collect::<Vec<_>>()
            .into_iter()
            .filter(|n| names.insert(n.clone()))
            .map(|n| SeratoCrate { file: self.file(&n).to_string_lossy().into(), name: n, paths: vec![] })
            .collect();
        out.extend(extra);
        out.sort_by_key(|c| c.name.to_lowercase());
        Ok(out)
    }

    pub fn crate_named(&self, name: &str) -> Result<Option<SeratoCrate>> {
        Ok(self.crates()?.into_iter().find(|c| c.name == name))
    }

    /// Absolute path of a track listed in a crate.
    pub fn absolute(&self, serato_path: &str) -> PathBuf {
        let mut p = PathBuf::from(self.volume());
        for part in serato_path.split('/').filter(|s| !s.is_empty()) {
            p.push(part);
        }
        p
    }

    /// The crate form of an absolute path, or None on another drive.
    pub fn relative(&self, path: &Path) -> Option<String> {
        let abs = std::path::absolute(path).ok()?;
        let a = path_key(Path::new(&root_prefix(&abs)));
        if a != path_key(Path::new(&self.volume())) {
            return None;
        }
        let parts: Vec<String> = abs
            .components()
            .filter_map(|c| match c {
                Component::Normal(s) => Some(s.to_string_lossy().to_string()),
                _ => None,
            })
            .collect();
        Some(parts.join("/"))
    }

    fn write(&self, name: &str, paths: &[String]) -> Result<()> {
        std::fs::create_dir_all(self.subcrates())?;
        let file = self.file(name);
        let prev = std::fs::read(&file).ok();
        atomic(&file, &crate_bytes(paths, prev.as_deref()))
    }

    fn clean_name(name: &str) -> Result<String> {
        let parts: Vec<String> = name.split("%%").map(crate_file_name).filter(|x| !x.is_empty()).collect();
        if parts.is_empty() {
            return no("Give the crate a name.");
        }
        Ok(parts.join("%%"))
    }

    /// Creates (or replaces the tracks of) a crate. Paths are absolute;
    /// tracks on another drive are left out and counted.
    pub fn save(&self, name: &str, abs_paths: &[String]) -> Result<(usize, usize)> {
        self.change(&format!("Save crate “{}”", name.replace("%%", " › ")), || {
            self.check()?;
            let n = Self::clean_name(name)?;
            let mut rel: Vec<String> = vec![];
            let mut seen = HashSet::new();
            let mut other = 0;
            for a in abs_paths {
                match self.relative(Path::new(a)) {
                    None => other += 1,
                    Some(r) => {
                        if seen.insert(r.clone()) {
                            rel.push(r);
                        }
                    }
                }
            }
            self.write(&n, &rel)?;
            Ok((rel.len(), other))
        })
    }

    /// Sets a crate's track list (Serato paths, in order).
    pub fn set_tracks(&self, name: &str, serato_paths: &[String]) -> Result<()> {
        self.change(&format!("Change crate “{}”", name.replace("%%", " › ")), || {
            self.check()?;
            let mut seen = HashSet::new();
            let list: Vec<String> = serato_paths.iter().filter(|p| seen.insert((*p).clone())).cloned().collect();
            self.write(name, &list)
        })
    }

    /// Renames a crate and moves its sub-crates with it.
    pub fn rename(&self, name: &str, new_name: &str) -> Result<()> {
        self.change(&format!("Rename crate “{}”", name.replace("%%", " › ")), || {
            self.check()?;
            let to = Self::clean_name(new_name)?;
            if to == name {
                return Ok(());
            }
            if to.starts_with(&format!("{name}%%")) {
                return no("A crate can't go inside itself.");
            }
            let all = self.crates()?;
            if all.iter().any(|c| c.name == to) {
                return no(format!("There is already a crate “{}”.", to.replace("%%", " › ")));
            }
            for c in &all {
                if c.name != name && !c.name.starts_with(&format!("{name}%%")) {
                    continue;
                }
                let target = format!("{to}{}", &c.name[name.len()..]);
                if Path::new(&c.file).is_file() {
                    std::fs::rename(&c.file, self.file(&target))?;
                } else {
                    self.write(&target, &[])?;
                }
            }
            Ok(())
        })
    }

    /// Moves a crate under `parent` (None: to the top level).
    pub fn move_to(&self, name: &str, parent: Option<&str>) -> Result<()> {
        let leaf = name.rsplit("%%").next().unwrap_or(name);
        match parent {
            None => self.rename(name, leaf),
            Some(p) => self.rename(name, &format!("{p}%%{leaf}")),
        }
    }

    /// Deletes a crate and its sub-crates. Tracks are not touched.
    pub fn delete(&self, name: &str) -> Result<usize> {
        self.change(&format!("Delete crate “{}”", name.replace("%%", " › ")), || {
            self.check()?;
            let mut n = 0;
            for c in self.crates()? {
                if c.name != name && !c.name.starts_with(&format!("{name}%%")) {
                    continue;
                }
                if Path::new(&c.file).is_file() {
                    std::fs::remove_file(&c.file)?;
                    n += 1;
                }
            }
            Ok(n)
        })
    }

    /// Deletes every crate in this `_Serato_` folder.
    pub fn delete_all(&self) -> Result<usize> {
        self.change("Delete every crate", || {
            self.check()?;
            let mut n = 0;
            if let Ok(rd) = std::fs::read_dir(self.subcrates()) {
                for e in rd.flatten() {
                    let p = e.path();
                    if p.is_file() && is_crate(&p) {
                        std::fs::remove_file(&p)?;
                        n += 1;
                    }
                }
            }
            Ok(n)
        })
    }

    /// Merges `names` into `into` (created when missing), keeping each track
    /// once. With `remove_sources` the merged crates are deleted afterwards.
    pub fn merge(&self, names: &[String], into: &str, remove_sources: bool) -> Result<usize> {
        self.change(&format!("Merge crates into “{}”", into.replace("%%", " › ")), || {
            let all: HashMap<String, SeratoCrate> = self.crates()?.into_iter().map(|c| (c.name.clone(), c)).collect();
            let target = Self::clean_name(into)?;
            let mut paths: Vec<String> = all.get(&target).map(|c| c.paths.clone()).unwrap_or_default();
            for n in names {
                for x in all.get(n).map(|c| c.paths.clone()).unwrap_or_default() {
                    if !paths.contains(&x) {
                        paths.push(x);
                    }
                }
            }
            self.write(&target, &paths)?;
            if remove_sources {
                for n in names {
                    if *n != target && self.file(n).is_file() {
                        self.delete(n)?;
                    }
                }
            }
            Ok(paths.len())
        })
    }

    /// Tracks of `name` whose files no longer exist.
    pub fn missing(&self, name: &str) -> Result<Vec<String>> {
        Ok(self
            .crate_named(name)?
            .map(|c| c.paths.into_iter().filter(|x| !self.absolute(x).is_file()).collect())
            .unwrap_or_default())
    }

    /// Removes tracks whose files are gone from a crate. Returns how many.
    pub fn remove_missing(&self, name: &str) -> Result<usize> {
        self.change(&format!("Remove missing tracks from “{}”", name.replace("%%", " › ")), || {
            let Some(c) = self.crate_named(name)? else { return Ok(0) };
            let keep: Vec<String> = c.paths.iter().filter(|x| self.absolute(x).is_file()).cloned().collect();
            let gone = c.paths.len() - keep.len();
            if gone > 0 {
                self.write(name, &keep)?;
            }
            Ok(gone)
        })
    }

    /// Writes `changes` (absolute path → field → text) into Serato's library
    /// so Serato shows them without a rescan. Unknown tracks are skipped.
    /// Returns (tracks changed, fields changed).
    pub fn update_database(&self, changes: &HashMap<String, BTreeMap<String, String>>) -> Result<(usize, usize)> {
        let f = self.database_path();
        if !f.is_file() {
            return Ok((0, 0));
        }
        let mut rel: HashMap<String, BTreeMap<String, String>> = HashMap::new();
        for (k, v) in changes {
            if let Some(r) = self.relative(Path::new(k)) {
                if !v.is_empty() {
                    rel.insert(r, v.clone());
                }
            }
        }
        if rel.is_empty() {
            return Ok((0, 0));
        }
        if std::fs::metadata(&f)?.len() > MAX_FILE {
            return no("Serato's library is too large to change.");
        }
        let (_, t, n) = update_database_bytes(&std::fs::read(&f)?, &rel)?;
        if n == 0 {
            return Ok((0, 0));
        }
        self.change(&format!("Update {t} track(s) in Serato's library"), || {
            // read again under the guard: Serato may have changed it meanwhile
            let (bytes, t, n) = update_database_bytes(&std::fs::read(&f)?, &rel)?;
            atomic(&f, &bytes)?;
            Ok((t, n))
        })
    }

    /// Puts a backup's crates and library back. The current state is backed
    /// up first, so a restore can itself be undone.
    pub fn restore(&self, backup_file: &Path, at_label: &str) -> Result<()> {
        self.change(&format!("Before restoring the backup of {at_label}"), || {
            let Some(b) = &self.backups else { return no("Backups are not set up.") };
            b.restore_into(backup_file, &self.dir)
        })
    }

    /// Serato's BPM and key for every track in its library, by path key.
    pub fn database_values(&self) -> HashMap<String, (Option<f64>, Option<String>)> {
        let f = self.database_path();
        match std::fs::metadata(&f) {
            Ok(m) if m.len() <= MAX_FILE => {}
            _ => return HashMap::new(),
        }
        let Ok(b) = std::fs::read(&f) else { return HashMap::new() };
        parse_database(&b)
            .into_iter()
            .filter_map(|(k, v)| path_key(&self.absolute(&k)).map(|pk| (pk, v)))
            .collect()
    }
}

/// How crate tracks can be sorted.
pub const CRATE_SORTS: &[(&str, &str)] = &[
    ("artist", "Artist"),
    ("title", "Title"),
    ("bpm", "BPM"),
    ("key", "Key (Camelot)"),
    ("genre", "Genre"),
    ("year", "Year"),
    ("energy", "Energy"),
];

/// "8A" → 15 (number × 2 − 1 for A), so keys sort round the Camelot wheel.
pub fn camelot_sort_key(key: Option<&str>) -> Option<i64> {
    let k = crate::analysis::normalize_key(key?)?;
    let n: i64 = k[..k.len() - 1].parse().ok()?;
    Some(n * 2 - i64::from(k.ends_with('A')))
}

/// What the catalogue knows about a track for crate lists and sorting.
#[derive(Debug, Clone, Serialize, Default)]
pub struct TrackFacts {
    pub id: i64,
    pub artist: Option<String>,
    pub title: Option<String>,
    pub bpm: Option<f64>,
    pub key: Option<String>,
    pub genre: Option<String>,
    pub year: Option<i64>,
    pub energy: Option<i64>,
}

pub fn facts_for(conn: &Connection, lib: &SeratoLib, paths: &[String]) -> Result<HashMap<String, TrackFacts>> {
    let mut st = conn.prepare_cached(
        "SELECT t.id, COALESCE(u.artist,t.artist), COALESCE(u.title,t.title), COALESCE(u.bpm,t.bpm_tag,a.bpm), \
         keynorm(COALESCE(u.musical_key,t.key_tag,a.camelot)), COALESCE(u.genre,t.genre), COALESCE(u.year,t.year), \
         COALESCE(u.energy,a.energy) FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id \
         LEFT JOIN analysis a ON a.track_id=t.id WHERE t.path_key=?1",
    )?;
    let mut out = HashMap::new();
    for x in paths {
        let Some(k) = path_key(&lib.absolute(x)) else { continue };
        let r = st.query_row([k], |r| {
            Ok(TrackFacts {
                id: r.get(0)?,
                artist: r.get(1)?,
                title: r.get(2)?,
                bpm: r.get(3)?,
                key: r.get(4)?,
                genre: r.get(5)?,
                year: r.get(6)?,
                energy: r.get::<_, Option<f64>>(7)?.map(|e| e.round() as i64),
            })
        });
        if let Ok(f) = r {
            out.insert(x.clone(), f);
        }
    }
    Ok(out)
}

#[derive(PartialEq, PartialOrd)]
enum SortVal {
    Num(f64),
    Text(String),
}

/// `paths` (Serato's form) in the order `by`. Unknown tracks keep their
/// order at the end.
pub fn sort_crate_paths(conn: &Connection, lib: &SeratoLib, paths: &[String], by: &str, descending: bool) -> Result<Vec<String>> {
    let facts = facts_for(conn, lib, paths)?;
    let key_of = |f: &TrackFacts| -> Option<SortVal> {
        match by {
            "artist" => Some(SortVal::Text(crate::text::fold(f.artist.as_deref().unwrap_or("")))),
            "title" => Some(SortVal::Text(crate::text::fold(f.title.as_deref().unwrap_or("")))),
            "bpm" => f.bpm.map(SortVal::Num),
            "key" => camelot_sort_key(f.key.as_deref()).map(|k| SortVal::Num(k as f64)),
            "genre" => Some(SortVal::Text(crate::text::fold(f.genre.as_deref().unwrap_or("")))),
            "year" => f.year.map(|y| SortVal::Num(y as f64)),
            "energy" => f.energy.map(|e| SortVal::Num(e as f64)),
            _ => None,
        }
    };
    let mut known: Vec<(SortVal, String)> = vec![];
    let mut rest = vec![];
    for x in paths {
        match facts.get(x).and_then(key_of) {
            Some(k) => known.push((k, x.clone())),
            None => rest.push(x.clone()),
        }
    }
    known.sort_by(|a, b| {
        let c = a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal);
        if descending {
            c.reverse()
        } else {
            c
        }
    });
    Ok(known.into_iter().map(|(_, x)| x).chain(rest).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(crate) fn closed() {
        RUNNING_OVERRIDE.store(1, Ordering::Relaxed);
    }

    #[test]
    fn crate_round_trip_keeps_header() {
        let b = crate_bytes(&["Music/a.mp3".into(), "Music/b.mp3".into()], None);
        assert_eq!(crate_tracks(&b), vec!["Music/a.mp3", "Music/b.mp3"]);
        let b2 = crate_bytes(&["Music/c.mp3".into()], Some(&b));
        assert_eq!(crate_tracks(&b2), vec!["Music/c.mp3"]);
        assert!(b2.starts_with(&b[..20]));
    }

    #[test]
    fn process_list_detection() {
        assert!(in_process_list("\"Serato DJ Pro.exe\",\"1234\",\"Console\"\n"));
        assert!(in_process_list("/Applications/Serato DJ Lite.app/Contents/MacOS/Serato DJ Lite\n"));
        assert!(!in_process_list("\"explorer.exe\",\"1\"\n\"Serato Studio.exe\",\"2\""));
    }

    #[test]
    fn file_names_are_cleaned() {
        assert_eq!(crate_file_name(" A/B:C%%D "), "A_B_C%D");
    }

    #[test]
    fn camelot_sorting() {
        assert_eq!(camelot_sort_key(Some("8A")), Some(15));
        assert_eq!(camelot_sort_key(Some("8B")), Some(16));
        assert_eq!(camelot_sort_key(Some("Am")), Some(15));
    }

    #[test]
    fn library_changes_are_backed_up_and_guarded() {
        closed();
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("_Serato_");
        std::fs::create_dir_all(dir.join("Subcrates")).unwrap();
        let music = tmp.path().join("Music");
        std::fs::create_dir_all(&music).unwrap();
        let a = music.join("a.mp3");
        std::fs::write(&a, b"x").unwrap();
        let lib = SeratoLib::new(&dir, Some(Backups::new(tmp.path().join("backups"))));
        let (n, other) = lib.save("House%%Deep", &[a.to_string_lossy().into()]).unwrap();
        assert_eq!((n, other), (1, 0));
        let names: Vec<String> = lib.crates().unwrap().into_iter().map(|c| c.name).collect();
        assert_eq!(names, vec!["House", "House%%Deep"]);
        lib.rename("House", "Club").unwrap();
        assert!(lib.crate_named("Club%%Deep").unwrap().is_some());
        lib.move_to("Club%%Deep", None).unwrap();
        assert!(lib.crate_named("Deep").unwrap().is_some());
        assert_eq!(lib.missing("Deep").unwrap().len(), 0);
        std::fs::remove_file(&a).unwrap();
        assert_eq!(lib.remove_missing("Deep").unwrap(), 1);
        let backups = lib.backups.as_ref().unwrap().list(None);
        assert!(backups.len() >= 4);
        assert!(backups[0].reason.starts_with("Remove missing"));
        // restore the first backup: no crates at all then
        let first = backups.last().unwrap();
        lib.restore(Path::new(&first.file), "then").unwrap();
        assert!(lib.crates().unwrap().is_empty());
        assert_eq!(lib.delete_all().unwrap(), 0);
    }

    #[test]
    fn database_text_fields_update_in_place() {
        let db = crate::serato_lib::fixtures::database(&[
            ("Music/a.mp3", &[(b"tbpm", "120"), (b"tgen", "House")]),
            ("Music/b.mp3", &[(b"tkey", "8A")]),
        ]);
        let mut ch = HashMap::new();
        ch.insert("music/A.mp3".to_string(), BTreeMap::from([("genre".to_string(), "Techno".to_string()), ("label".to_string(), "Lab".to_string())]));
        let (out, t, f) = update_database_bytes(&db, &ch).unwrap();
        assert_eq!((t, f), (1, 2));
        let parsed = parse_database(&out);
        assert_eq!(parsed["Music/a.mp3"].0, Some(120.0));
        assert_eq!(parsed["Music/b.mp3"].1.as_deref(), Some("8A"));
        assert!(update_database_bytes(&out[..out.len() - 3], &ch).is_err());
    }
}
