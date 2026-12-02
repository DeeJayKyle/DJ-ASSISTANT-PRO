//! Read-only Serato library import and marker reading.
//!
//! * `database V2` (in a `_Serato_` folder) is read into memory and parsed
//!   strictly; a file that doesn't parse cleanly from start to end is refused.
//!   It is never opened for writing.
//! * Hot cues, loops, track colour (Serato Markers2) and the beatgrid (Serato
//!   BeatGrid) are read from a file's own tags for display. They are never
//!   written; tag writes elsewhere verify these frames survive byte for byte.
//!
//! The layouts are community-documented, not published by Serato, and may
//! change. Unknown chunks and entries are skipped, never guessed at.
use crate::db::now_ms;
use crate::error::{invalid, Result};
use crate::paths;
use rusqlite::{params, Connection};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};

#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct DbTrack {
    pub path: String,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub genre: Option<String>,
    pub bpm: Option<String>,
    pub key: Option<String>,
    pub year: Option<String>,
    pub label: Option<String>,
    pub grouping: Option<String>,
    pub comment: Option<String>,
    pub missing: bool,
}

fn chunks<'a>(b: &'a [u8], what: &str) -> std::result::Result<Vec<(&'a [u8], &'a [u8])>, String> {
    let mut out = vec![];
    let mut i = 0usize;
    while i < b.len() {
        if i + 8 > b.len() {
            return Err(format!("Serato's {what} looks damaged (truncated header at byte {i})"));
        }
        let tag = &b[i..i + 4];
        let len = u32::from_be_bytes([b[i + 4], b[i + 5], b[i + 6], b[i + 7]]) as usize;
        let end = i.checked_add(8 + len).filter(|e| *e <= b.len()).ok_or_else(|| format!("Serato's {what} looks damaged (chunk runs past the end at byte {i})"))?;
        out.push((tag, &b[i + 8..end]));
        i = end;
    }
    Ok(out)
}

fn utf16be(b: &[u8]) -> String {
    let units: Vec<u16> = b.chunks_exact(2).map(|c| u16::from_be_bytes([c[0], c[1]])).collect();
    String::from_utf16_lossy(&units).trim_end_matches('\0').to_string()
}

/// Parse `database V2`. Strict: any structural damage is an error.
pub fn parse_database_v2(b: &[u8]) -> std::result::Result<(Option<String>, Vec<DbTrack>), String> {
    let mut version = None;
    let mut tracks = vec![];
    for (tag, data) in chunks(b, "library (database V2)")? {
        match tag {
            b"vrsn" => version = Some(utf16be(data)),
            b"otrk" => {
                let mut t = DbTrack::default();
                for (ft, fd) in chunks(data, "library (database V2)")? {
                    let s = || {
                        let v = utf16be(fd);
                        (!v.trim().is_empty()).then_some(v)
                    };
                    match ft {
                        b"pfil" => t.path = utf16be(fd),
                        b"tsng" => t.title = s(),
                        b"tart" => t.artist = s(),
                        b"talb" => t.album = s(),
                        b"tgen" => t.genre = s(),
                        b"tbpm" => t.bpm = s(),
                        b"tkey" => t.key = s(),
                        b"ttyr" => t.year = s(),
                        b"tlbl" => t.label = s(),
                        b"tgrp" => t.grouping = s(),
                        b"tcom" => t.comment = s(),
                        b"bmis" => t.missing = fd.first().copied().unwrap_or(0) != 0,
                        _ => {}
                    }
                }
                if !t.path.is_empty() {
                    tracks.push(t);
                }
            }
            _ => {}
        }
    }
    Ok((version, tracks))
}

fn volume_root(dir: &Path) -> PathBuf {
    let mut root = PathBuf::new();
    for c in dir.components() {
        match c {
            Component::Prefix(_) | Component::RootDir => root.push(c.as_os_str()),
            _ => break,
        }
    }
    root
}

/// Serato stores paths relative to the root of the drive its `_Serato_`
/// folder is on.
pub fn resolve(serato_dir: &Path, p: &str) -> PathBuf {
    let rel = p.trim_start_matches(['/', '\\']);
    let pb = Path::new(rel);
    if pb.is_absolute() { pb.to_path_buf() } else { volume_root(serato_dir).join(rel.replace('\\', "/")) }
}

/// Likely `_Serato_` folders: the user's Music folder and the top of every
/// drive that holds a library folder. Only looked at, never changed.
pub fn detect(conn: &Connection, home: Option<&Path>) -> Result<Vec<Value>> {
    let mut cands: Vec<PathBuf> = vec![];
    if let Some(h) = home {
        cands.push(h.join("Music").join("_Serato_"));
    }
    let roots: Vec<String> = conn.prepare("SELECT path FROM library_roots")?.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
    for r in roots {
        cands.push(volume_root(Path::new(&r)).join("_Serato_"));
        cands.push(Path::new(&r).join("_Serato_"));
    }
    let mut seen = std::collections::HashSet::new();
    let mut out = vec![];
    for c in cands {
        if !seen.insert(c.clone()) || !c.is_dir() {
            continue;
        }
        let db = c.join("database V2");
        let crates = std::fs::read_dir(c.join("Subcrates")).map(|d| d.filter_map(|e| e.ok()).filter(|e| e.path().extension().is_some_and(|x| x == "crate")).count()).unwrap_or(0);
        out.push(json!({
            "path": c.to_string_lossy(),
            "has_database": db.is_file(),
            "database_bytes": std::fs::metadata(&db).map(|m| m.len()).ok(),
            "crates": crates,
            "modified": std::fs::metadata(&db).ok().and_then(|m| m.modified().ok()).and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis() as i64),
        }));
    }
    Ok(out)
}

/// Read `database V2` (never written) and record what Serato knows about each
/// track in `serato_tracks`, matched to catalogue tracks by path. The
/// catalogue's own values are not changed; differences can be reviewed.
pub fn import_library(conn: &Connection, serato_dir: &Path) -> Result<Value> {
    let db = serato_dir.join("database V2");
    if !db.is_file() {
        return invalid("No “database V2” in that folder. Choose the _Serato_ folder (in your Music folder or at the top of an external drive).");
    }
    let bytes = std::fs::read(&db)?; // read-only
    let (version, tracks) = parse_database_v2(&bytes).map_err(crate::error::Error::Invalid)?;
    let mut index: HashMap<String, i64> = HashMap::new();
    for r in conn.prepare("SELECT path_key, id FROM tracks WHERE removed_at IS NULL")?.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))? {
        let (k, v) = r?;
        index.insert(k, v);
    }
    let tx = conn.unchecked_transaction()?;
    let (mut matched, mut flagged_missing) = (0, 0);
    let mut unmatched_examples = vec![];
    let t = now_ms();
    for tr in &tracks {
        let full = resolve(serato_dir, &tr.path);
        let full_s = full.to_string_lossy().to_string();
        let key = paths::path_key_with(&full_s, paths::CASE_INSENSITIVE);
        let id = index.get(&key).copied();
        if id.is_some() {
            matched += 1;
        } else if unmatched_examples.len() < 20 {
            unmatched_examples.push(full_s.clone());
        }
        if tr.missing {
            flagged_missing += 1;
        }
        tx.execute(
            "INSERT INTO serato_tracks(path_key, path, track_id, bpm, musical_key, title, artist, album, genre, grouping, label, year, comment, missing, imported_at) \
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15) \
             ON CONFLICT(path_key) DO UPDATE SET path=excluded.path, track_id=excluded.track_id, bpm=excluded.bpm, musical_key=excluded.musical_key, title=excluded.title, artist=excluded.artist, album=excluded.album, genre=excluded.genre, grouping=excluded.grouping, label=excluded.label, year=excluded.year, comment=excluded.comment, missing=excluded.missing, imported_at=excluded.imported_at",
            params![key, full_s, id, tr.bpm.as_deref().and_then(|b| b.trim().parse::<f64>().ok()), tr.key, tr.title, tr.artist, tr.album, tr.genre, tr.grouping, tr.label, tr.year, tr.comment, tr.missing, t],
        )?;
    }
    tx.commit()?;
    Ok(json!({
        "version": version, "tracks": tracks.len(), "matched": matched, "unmatched": tracks.len() - matched,
        "missing_in_serato": flagged_missing, "unmatched_examples": unmatched_examples,
        "note": "Serato's library was read only; nothing in _Serato_ was changed. Tracks not found in DJ Assistant are usually in folders you haven't added yet.",
    }))
}

/// Where Serato and the catalogue disagree on BPM, key or genre (matched tracks).
pub fn differences(conn: &Connection, limit: i64) -> Result<Vec<Value>> {
    let mut st = conn.prepare(
        "SELECT s.track_id, t.artist, t.title, s.bpm, COALESCE(u.bpm, t.bpm), s.musical_key, COALESCE(u.musical_key, t.musical_key), s.genre, COALESCE(u.genre, t.genre) \
         FROM serato_tracks s JOIN tracks t ON t.id=s.track_id LEFT JOIN track_user u ON u.track_id=t.id \
         WHERE (s.bpm IS NOT NULL AND COALESCE(u.bpm, t.bpm) IS NOT NULL AND abs(s.bpm - COALESCE(u.bpm, t.bpm)) > 0.6) \
            OR (s.musical_key IS NOT NULL AND COALESCE(u.musical_key, t.musical_key) IS NOT NULL AND lower(s.musical_key) <> lower(COALESCE(u.musical_key, t.musical_key))) \
            OR (s.genre IS NOT NULL AND COALESCE(u.genre, t.genre) IS NOT NULL AND lower(s.genre) <> lower(COALESCE(u.genre, t.genre))) \
         LIMIT ?1",
    )?;
    let rows = st
        .query_map([limit.clamp(1, 5000)], |r| {
            Ok(json!({
                "track_id": r.get::<_, i64>(0)?, "artist": r.get::<_, Option<String>>(1)?, "title": r.get::<_, Option<String>>(2)?,
                "serato": {"bpm": r.get::<_, Option<f64>>(3)?, "key": r.get::<_, Option<String>>(5)?, "genre": r.get::<_, Option<String>>(7)?},
                "catalogue": {"bpm": r.get::<_, Option<f64>>(4)?, "key": r.get::<_, Option<String>>(6)?, "genre": r.get::<_, Option<String>>(8)?},
            }))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

pub fn summary(conn: &Connection) -> Result<Value> {
    let (n, m, at): (i64, i64, Option<i64>) = conn.query_row(
        "SELECT COUNT(*), COUNT(track_id), MAX(imported_at) FROM serato_tracks",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    Ok(json!({"tracks": n, "matched": m, "imported_at": at}))
}

// ---------------- markers ----------------

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Marker {
    pub kind: &'static str, // "cue" | "loop"
    pub slot: u8,
    pub start_ms: u32,
    pub end_ms: Option<u32>,
    pub color: String,
    pub name: String,
    pub locked: bool,
}

#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Markers {
    pub cues: Vec<Marker>,
    pub loops: Vec<Marker>,
    pub color: Option<String>,
    pub bpm_locked: bool,
    pub beatgrid: Vec<GridMarker>,
    pub grid_bpm: Option<f32>,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct GridMarker {
    pub position_s: f32,
    pub beats_to_next: Option<u32>,
    pub bpm: Option<f32>,
}

fn hex(r: u8, g: u8, b: u8) -> String {
    format!("#{r:02X}{g:02X}{b:02X}")
}

fn cstr(b: &[u8]) -> String {
    let end = b.iter().position(|x| *x == 0).unwrap_or(b.len());
    String::from_utf8_lossy(&b[..end]).to_string()
}

fn b64(text: &[u8]) -> Option<Vec<u8>> {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut clean: Vec<u8> = text.iter().copied().filter(|c| T.contains(c)).collect();
    if clean.len() % 4 == 1 {
        clean.pop();
    }
    let mut out = Vec::with_capacity(clean.len() * 3 / 4);
    for ch in clean.chunks(4) {
        let mut v = [0u32; 4];
        for (i, c) in ch.iter().enumerate() {
            v[i] = T.iter().position(|x| x == c)? as u32;
        }
        let n = (v[0] << 18) | (v[1] << 12) | (v[2] << 6) | v[3];
        out.push((n >> 16) as u8);
        if ch.len() > 2 {
            out.push((n >> 8) as u8);
        }
        if ch.len() > 3 {
            out.push(n as u8);
        }
    }
    Some(out)
}

/// Markers2 tag data (`01 01` + base64 text) → cues/loops/colour.
pub fn parse_markers2(data: &[u8], m: &mut Markers) {
    if data.len() < 3 || data[0] != 1 || data[1] != 1 {
        return;
    }
    let end = data[2..].iter().position(|x| *x == 0).map(|p| p + 2).unwrap_or(data.len());
    let Some(b) = b64(&data[2..end]) else { return };
    if b.len() < 2 || b[0] != 1 || b[1] != 1 {
        return;
    }
    let mut o = 2;
    while o < b.len() {
        let Some(ne) = b[o..].iter().position(|x| *x == 0).map(|p| p + o) else { break };
        if ne == o {
            break;
        }
        let name = String::from_utf8_lossy(&b[o..ne]).to_string();
        o = ne + 1;
        if o + 4 > b.len() {
            break;
        }
        let len = u32::from_be_bytes([b[o], b[o + 1], b[o + 2], b[o + 3]]) as usize;
        o += 4;
        if o + len > b.len() {
            break;
        }
        let e = &b[o..o + len];
        o += len;
        let u32at = |i: usize| u32::from_be_bytes([e[i], e[i + 1], e[i + 2], e[i + 3]]);
        match name.as_str() {
            "CUE" if e.len() >= 12 => {
                let slot = e[1] + 1;
                if !m.cues.iter().any(|c| c.slot == slot) {
                    m.cues.push(Marker { kind: "cue", slot, start_ms: u32at(2), end_ms: None, color: hex(e[7], e[8], e[9]), name: cstr(&e[12..]), locked: false });
                }
            }
            "LOOP" if e.len() >= 20 => {
                let slot = e[1] + 1;
                let (s, t) = (u32at(2), u32at(6));
                if t > s && !m.loops.iter().any(|c| c.slot == slot) {
                    m.loops.push(Marker { kind: "loop", slot, start_ms: s, end_ms: Some(t), color: hex(e[15], e[16], e[17]), name: cstr(&e[20..]), locked: e[19] != 0 });
                }
            }
            "COLOR" if e.len() >= 4 => {
                if m.color.is_none() {
                    m.color = Some(hex(e[1], e[2], e[3]));
                }
            }
            "BPMLOCK" if !e.is_empty() => m.bpm_locked = e[0] != 0,
            _ => {}
        }
    }
    m.cues.sort_by_key(|c| c.slot);
    m.loops.sort_by_key(|c| c.slot);
}

/// "Serato BeatGrid" data: `01 00`, u32 count, markers (non-terminal: f32
/// position s, u32 beats to next; terminal: f32 position, f32 bpm), footer.
pub fn parse_beatgrid(b: &[u8], m: &mut Markers) {
    if b.len() < 6 || b[0] != 1 || b[1] != 0 {
        return;
    }
    let n = u32::from_be_bytes([b[2], b[3], b[4], b[5]]) as usize;
    if n == 0 || n > 10_000 || b.len() < 6 + n * 8 {
        return;
    }
    for i in 0..n {
        let o = 6 + i * 8;
        let pos = f32::from_be_bytes([b[o], b[o + 1], b[o + 2], b[o + 3]]);
        if !pos.is_finite() {
            return;
        }
        if i + 1 == n {
            let bpm = f32::from_be_bytes([b[o + 4], b[o + 5], b[o + 6], b[o + 7]]);
            let bpm = (bpm.is_finite() && bpm > 0.0 && bpm < 1000.0).then_some(bpm);
            m.grid_bpm = bpm;
            m.beatgrid.push(GridMarker { position_s: pos, beats_to_next: None, bpm });
        } else {
            m.beatgrid.push(GridMarker { position_s: pos, beats_to_next: Some(u32::from_be_bytes([b[o + 4], b[o + 5], b[o + 6], b[o + 7]])), bpm: None });
        }
    }
}

/// Read Serato's markers from a file's tags (MP3 GEOB frames; FLAC/Ogg Vorbis
/// comments). Never writes. Other formats return empty markers.
pub fn read_markers(path: &Path) -> Markers {
    let mut m = Markers::default();
    let ext = path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    let r = std::panic::catch_unwind(|| -> Option<Markers> {
        use lofty::config::ParseOptions;
        use lofty::file::AudioFile;
        let mut f = std::fs::File::open(path).ok()?;
        let mut m = Markers::default();
        match ext.as_str() {
            "mp3" => {
                let file = lofty::mpeg::MpegFile::read_from(&mut f, ParseOptions::new().read_properties(false)).ok()?;
                for fr in file.id3v2()?.iter() {
                    if fr.id_str() != "GEOB" {
                        continue;
                    }
                    if let lofty::id3::v2::Frame::Binary(bf) = fr {
                        if let Ok(g) = lofty::id3::v2::GeneralEncapsulatedObject::parse(&bf.data, lofty::id3::v2::FrameFlags::default()) {
                            match g.descriptor.as_deref() {
                                Some("Serato Markers2") => parse_markers2(&g.data, &mut m),
                                Some("Serato BeatGrid") => parse_beatgrid(&g.data, &mut m),
                                _ => {}
                            }
                        }
                    }
                }
            }
            "flac" => {
                let file = lofty::flac::FlacFile::read_from(&mut f, ParseOptions::new().read_properties(false)).ok()?;
                let vc = file.vorbis_comments()?;
                for (k, v) in vc.items() {
                    // The Vorbis value is base64 of the GEOB-style body (mime, NUL, name, NUL, data).
                    let target = if k.eq_ignore_ascii_case("SERATO_MARKERS_V2") { 1 } else if k.eq_ignore_ascii_case("SERATO_BEATGRID") { 2 } else { 0 };
                    if target == 0 {
                        continue;
                    }
                    let Some(raw) = b64(v.as_bytes()) else { continue };
                    // skip "application/octet-stream\0\0<name>\0"
                    let mut zeros = 0;
                    let mut start = None;
                    for (i, c) in raw.iter().enumerate() {
                        if *c == 0 {
                            zeros += 1;
                            if zeros == 3 {
                                start = Some(i + 1);
                                break;
                            }
                        }
                    }
                    let Some(s) = start else { continue };
                    if target == 1 { parse_markers2(&raw[s..], &mut m) } else { parse_beatgrid(&raw[s..], &mut m) }
                }
            }
            _ => {}
        }
        Some(m)
    });
    if let Ok(Some(x)) = r {
        m = x;
    }
    m
}

#[doc(hidden)]
pub mod fixtures {
    //! Builders for synthetic Serato data (tests only).
    fn put(out: &mut Vec<u8>, tag: &[u8; 4], data: &[u8]) {
        out.extend(tag);
        out.extend((data.len() as u32).to_be_bytes());
        out.extend(data);
    }
    fn u16s(s: &str) -> Vec<u8> {
        s.encode_utf16().flat_map(|u| u.to_be_bytes()).collect()
    }
    pub fn database(tracks: &[(&str, &[(&[u8; 4], &str)])]) -> Vec<u8> {
        let mut out = vec![];
        put(&mut out, b"vrsn", &u16s("2.0/Serato Scratch LIVE Database"));
        for (path, fields) in tracks {
            let mut t = vec![];
            put(&mut t, b"ttyp", &u16s("mp3"));
            put(&mut t, b"pfil", &u16s(path));
            for (tag, v) in fields.iter() {
                put(&mut t, tag, &u16s(v));
            }
            put(&mut t, b"bmis", &[0]);
            put(&mut t, b"uadd", &[0, 0, 0, 1]); // unknown chunk, skipped
            put(&mut out, b"otrk", &t);
        }
        out
    }
    pub fn b64enc(b: &[u8]) -> String {
        const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut s = String::new();
        for c in b.chunks(3) {
            let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
            for i in 0..=c.len() {
                s.push(T[(n >> (18 - 6 * i) & 63) as usize] as char);
            }
        }
        s
    }
    pub fn markers2(cues: &[(u8, u32, [u8; 3], &str)], loops: &[(u8, u32, u32, &str)], color: Option<[u8; 3]>) -> Vec<u8> {
        let mut body = vec![1u8, 1];
        let mut entry = |name: &str, data: Vec<u8>| {
            body.extend(name.as_bytes());
            body.push(0);
            body.extend((data.len() as u32).to_be_bytes());
            body.extend(data);
        };
        if let Some(c) = color {
            entry("COLOR", vec![0, c[0], c[1], c[2]]);
        }
        for (slot, ms, rgb, name) in cues {
            let mut d = vec![0, *slot];
            d.extend(ms.to_be_bytes());
            d.extend([0, rgb[0], rgb[1], rgb[2], 0, 0]);
            d.extend(name.as_bytes());
            d.push(0);
            entry("CUE", d);
        }
        for (slot, s, e, name) in loops {
            let mut d = vec![0, *slot];
            d.extend(s.to_be_bytes());
            d.extend(e.to_be_bytes());
            d.extend([0xff, 0xff, 0xff, 0xff, 0, 0x27, 0xaa, 0xe1, 0, 1]);
            d.extend(name.as_bytes());
            d.push(0);
            entry("LOOP", d);
        }
        entry("BPMLOCK", vec![1]);
        body.push(0);
        let mut out = vec![1u8, 1];
        out.extend(b64enc(&body).trim_end_matches('=').as_bytes());
        out.push(0);
        out
    }
    pub fn beatgrid(markers: &[(f32, u32)], last: (f32, f32)) -> Vec<u8> {
        let mut out = vec![1u8, 0];
        out.extend(((markers.len() + 1) as u32).to_be_bytes());
        for (p, n) in markers {
            out.extend(p.to_be_bytes());
            out.extend(n.to_be_bytes());
        }
        out.extend(last.0.to_be_bytes());
        out.extend(last.1.to_be_bytes());
        out.push(0);
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn database_v2_round_trip_and_damage_refused() {
        let db = fixtures::database(&[
            ("Music/Afro/a.mp3", &[(b"tsng", "Sunrise"), (b"tart", "Lagos Lights"), (b"tbpm", "104.00"), (b"tkey", "8A")]),
            ("Music/Ünïcode/b.flac", &[(b"tgen", "House")]),
        ]);
        let (v, t) = parse_database_v2(&db).unwrap();
        assert!(v.unwrap().starts_with("2.0"));
        assert_eq!(t.len(), 2);
        assert_eq!(t[0].title.as_deref(), Some("Sunrise"));
        assert_eq!(t[0].bpm.as_deref(), Some("104.00"));
        assert_eq!(t[1].path, "Music/Ünïcode/b.flac");
        let mut bad = db.clone();
        bad.truncate(db.len() - 3);
        assert!(parse_database_v2(&bad).is_err());
        let mut lie = db.clone();
        lie[4] = 0x7f; // vrsn length points past the end
        assert!(parse_database_v2(&lie).is_err());
    }

    #[test]
    fn markers2_and_beatgrid_parse() {
        let mut m = Markers::default();
        parse_markers2(&fixtures::markers2(&[(0, 1500, [0xcc, 0, 0], "Drop"), (3, 64000, [0, 0xcc, 0], "")], &[(0, 1000, 9000, "Intro loop")], Some([0xff, 0x99, 0])), &mut m);
        assert_eq!(m.cues.len(), 2);
        assert_eq!(m.cues[0].slot, 1);
        assert_eq!(m.cues[0].start_ms, 1500);
        assert_eq!(m.cues[0].color, "#CC0000");
        assert_eq!(m.cues[0].name, "Drop");
        assert_eq!(m.cues[1].slot, 4);
        assert_eq!(m.loops[0].end_ms, Some(9000));
        assert!(m.loops[0].locked);
        assert_eq!(m.color.as_deref(), Some("#FF9900"));
        assert!(m.bpm_locked);
        parse_beatgrid(&fixtures::beatgrid(&[(0.12, 64)], (30.5, 124.0)), &mut m);
        assert_eq!(m.beatgrid.len(), 2);
        assert_eq!(m.grid_bpm, Some(124.0));
        // garbage never panics
        let mut g = Markers::default();
        parse_markers2(&[1, 1, b'!', b'@', 0], &mut g);
        parse_beatgrid(&[1, 0, 0xff, 0xff, 0xff, 0xff], &mut g);
        assert_eq!(g, Markers::default());
    }

    #[test]
    fn import_is_read_only_and_matches_by_path() {
        let dir = tempfile::tempdir().unwrap();
        let serato = dir.path().join("_Serato_");
        std::fs::create_dir_all(&serato).unwrap();
        let music = dir.path().join("Music");
        std::fs::create_dir_all(&music).unwrap();
        let rel = music.strip_prefix(volume_root(&music)).unwrap().join("a.mp3");
        let db = fixtures::database(&[(&rel.to_string_lossy(), &[(b"tbpm", "128"), (b"tgen", "Techno")]), ("Elsewhere/x.mp3", &[])]);
        std::fs::write(serato.join("database V2"), &db).unwrap();
        let conn = crate::db::open_in_memory().unwrap();
        let full = music.join("a.mp3").to_string_lossy().to_string();
        conn.execute("INSERT INTO library_roots(path, path_key, added_at) VALUES (?1, ?1, 0)", [music.to_string_lossy()]).unwrap();
        let root: i64 = conn.last_insert_rowid();
        conn.execute(
            "INSERT INTO tracks(uid, root_id, path, path_key, rel_path, file_name, extension, file_size, read_status, first_seen_at, last_seen_at) VALUES ('u1', ?1, ?2, ?3, 'a.mp3', 'a.mp3', 'mp3', 1, 'ok', 0, 0)",
            params![root, full, paths::path_key_with(&full, paths::CASE_INSENSITIVE)],
        ).unwrap();
        let before = std::fs::read(serato.join("database V2")).unwrap();
        let r = import_library(&conn, &serato).unwrap();
        assert_eq!(r["tracks"], 2);
        assert_eq!(r["matched"], 1);
        assert_eq!(std::fs::read(serato.join("database V2")).unwrap(), before, "never written");
        // repeat-safe
        import_library(&conn, &serato).unwrap();
        assert_eq!(summary(&conn).unwrap()["tracks"], 2);
    }
}
