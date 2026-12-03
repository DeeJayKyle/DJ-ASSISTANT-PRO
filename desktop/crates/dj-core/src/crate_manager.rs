//! Crate manager: the full crate tree with problems flagged (empty crates,
//! crates whose tracks are all missing, same-name crates side by side), tidy
//! actions for DJ Assistant crates, and a read-only look at Serato's own crate
//! tree (including crates Serato may not be showing).
//!
//! Every action here changes crate lists only. Music files are never touched,
//! and Serato's `_Serato_` folder is only read.
use crate::crates;
use crate::db::now_ms;
use crate::error::{invalid, Result};
use crate::paths;
use crate::serato::parse_crate;
use rusqlite::{params, Connection};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::path::{Component, Path, PathBuf};

#[derive(Debug, Clone, Serialize)]
pub struct Node {
    pub id: i64,
    pub name: String,
    pub kind: String,
    pub parent_id: Option<i64>,
    pub path: String,
    pub tracks: i64,
    pub missing: i64,
    pub children: i64,
    pub issues: Vec<String>,
}

/// Every DJ Assistant crate with its full path and any problems found.
pub fn app_tree(conn: &Connection) -> Result<Vec<Node>> {
    let all = crates::list(conn)?;
    let by_id: HashMap<i64, &crates::Crate> = all.iter().map(|c| (c.id, c)).collect();
    let mut children: HashMap<i64, i64> = HashMap::new();
    let mut sibling_names: HashMap<(Option<i64>, String), i64> = HashMap::new();
    for c in &all {
        if let Some(p) = c.parent_id {
            *children.entry(p).or_default() += 1;
        }
        *sibling_names
            .entry((c.parent_id, crate::text::fold(&c.name)))
            .or_default() += 1;
    }
    let mut missing: HashMap<i64, i64> = HashMap::new();
    {
        let mut stmt = conn.prepare(
            "SELECT ct.crate_id, COUNT(*) FROM crate_tracks ct JOIN tracks t ON t.id=ct.track_id
             WHERE ct.mode='include' AND t.presence='missing' GROUP BY ct.crate_id",
        )?;
        for r in stmt.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?)))? {
            let (k, v) = r?;
            missing.insert(k, v);
        }
    }
    let path_of = |c: &crates::Crate| {
        let mut parts = vec![c.name.clone()];
        let mut seen = HashSet::new();
        let mut cur = c.parent_id;
        while let Some(p) = cur {
            if !seen.insert(p) {
                break;
            }
            match by_id.get(&p) {
                Some(pc) => {
                    parts.push(pc.name.clone());
                    cur = pc.parent_id;
                }
                None => break,
            }
        }
        parts.reverse();
        parts.join(" / ")
    };
    let mut out = vec![];
    for c in &all {
        let kids = children.get(&c.id).copied().unwrap_or(0);
        let miss = missing.get(&c.id).copied().unwrap_or(0);
        let mut issues = vec![];
        if c.track_count == 0 && kids == 0 {
            if miss > 0 {
                issues.push("all_missing".to_string());
            } else {
                issues.push("empty".to_string());
            }
        } else if miss > 0 {
            issues.push("some_missing".to_string());
        }
        if sibling_names
            .get(&(c.parent_id, crate::text::fold(&c.name)))
            .copied()
            .unwrap_or(0)
            > 1
        {
            issues.push("same_name".to_string());
        }
        out.push(Node {
            id: c.id,
            name: c.name.clone(),
            kind: c.kind.clone(),
            parent_id: c.parent_id,
            path: path_of(c),
            tracks: c.track_count,
            missing: miss,
            children: kids,
            issues,
        });
    }
    out.sort_by_key(|n| n.path.to_lowercase());
    Ok(out)
}

/// Delete crates that are still empty (no tracks, not even missing ones, and
/// no sub-crates). Crates that gained tracks since the preview are skipped.
/// Crates holding only missing tracks are kept, so a later relink can restore them.
pub fn delete_empty(conn: &Connection, ids: &[i64]) -> Result<Value> {
    let tree = app_tree(conn)?;
    let empty: HashSet<i64> = tree
        .iter()
        .filter(|n| n.tracks == 0 && n.missing == 0 && n.children == 0 && n.kind == "manual")
        .map(|n| n.id)
        .collect();
    let mut deleted = vec![];
    let mut skipped = vec![];
    for id in ids {
        if empty.contains(id) {
            crates::delete(conn, *id)?;
            deleted.push(*id);
        } else {
            skipped.push(*id);
        }
    }
    Ok(json!({"deleted": deleted, "skipped": skipped,
        "note": "Only crate lists were removed. No music files were touched."}))
}

/// Merge crates into one: the target gains every manual track of the sources,
/// sub-crates move under the target, then the sources are removed.
pub fn merge(conn: &Connection, target: i64, sources: &[i64]) -> Result<Value> {
    if sources.is_empty() || sources.contains(&target) {
        return invalid("choose a target crate and at least one other crate to merge into it");
    }
    let t = crates::get(conn, target)?;
    if t.kind != "manual" {
        return invalid(
            "merge into a normal (manual) crate; smart crates fill themselves from rules",
        );
    }
    // Refuse to merge an ancestor of the target into it (it would orphan the target).
    let mut cur = t.parent_id;
    while let Some(p) = cur {
        if sources.contains(&p) {
            return invalid("a crate can't be merged into one of its own sub-crates");
        }
        cur = crates::get(conn, p)?.parent_id;
    }
    let tx = conn.unchecked_transaction()?;
    let mut moved = 0usize;
    for s in sources {
        crates::get(&tx, *s)?;
        moved += tx.execute(
            "INSERT OR IGNORE INTO crate_tracks(crate_id, track_id, mode, position, added_at)
             SELECT ?1, track_id, 'include', position, ?3 FROM crate_tracks WHERE crate_id=?2 AND mode='include'",
            params![target, s, now_ms()],
        )?;
        tx.execute(
            "UPDATE crates SET parent_id=?1 WHERE parent_id=?2",
            params![target, s],
        )?;
        tx.execute("DELETE FROM crates WHERE id=?1", params![s])?;
    }
    tx.commit()?;
    Ok(
        json!({"target": target, "merged": sources.len(), "tracks_added": moved,
        "note": "Only crate lists changed. No music files were touched."}),
    )
}

// ---------- Serato (read only) ----------

#[derive(Debug, Clone, Serialize)]
pub struct SeratoCrate {
    pub file: String,
    pub path: String,
    pub depth: usize,
    pub tracks: usize,
    pub missing: usize,
    pub in_library: usize,
    pub empty: bool,
    /// Not listed in Serato's crate order file (it may be hidden or new).
    pub not_in_order: bool,
    pub modified: Option<i64>,
}

fn volume_root(serato_dir: &Path) -> PathBuf {
    let mut root = PathBuf::new();
    for c in serato_dir.components() {
        match c {
            Component::Prefix(_) | Component::RootDir => root.push(c.as_os_str()),
            _ => break,
        }
    }
    root
}

/// Decode a small Serato text file that may be UTF-16 (BE/LE) or UTF-8.
pub fn decode_text(b: &[u8]) -> String {
    let utf16 = |be: bool, d: &[u8]| {
        let u: Vec<u16> = d
            .chunks_exact(2)
            .map(|c| {
                if be {
                    u16::from_be_bytes([c[0], c[1]])
                } else {
                    u16::from_le_bytes([c[0], c[1]])
                }
            })
            .collect();
        String::from_utf16_lossy(&u)
    };
    if b.starts_with(&[0xFE, 0xFF]) {
        return utf16(true, &b[2..]);
    }
    if b.starts_with(&[0xFF, 0xFE]) {
        return utf16(false, &b[2..]);
    }
    let zeros_even = b.iter().step_by(2).filter(|x| **x == 0).count();
    let zeros_odd = b.iter().skip(1).step_by(2).filter(|x| **x == 0).count();
    if b.len() >= 4 && zeros_even > b.len() / 4 {
        return utf16(true, b);
    }
    if b.len() >= 4 && zeros_odd > b.len() / 4 {
        return utf16(false, b);
    }
    String::from_utf8_lossy(b).to_string()
}

/// Crate names listed in `neworder.pref` (`[crate]Name%%Sub`), folded.
pub fn crate_order(serato_dir: &Path) -> Option<HashSet<String>> {
    let b = std::fs::read(serato_dir.join("neworder.pref")).ok()?;
    if b.len() > 8 * 1024 * 1024 {
        return None;
    }
    let text = decode_text(&b);
    let set: HashSet<String> = text
        .lines()
        .filter_map(|l| l.trim().strip_prefix("[crate]"))
        .map(|n| crate::text::fold(n.trim()))
        .collect();
    if set.is_empty() {
        None
    } else {
        Some(set)
    }
}

/// Serato's crate tree, read from `_Serato_/Subcrates`. Track paths are
/// checked on disk to count missing files.
pub fn serato_tree(conn: &Connection, serato_dir: &Path) -> Result<Value> {
    let sub = serato_dir.join("Subcrates");
    if !sub.is_dir() {
        return invalid("That folder has no Subcrates folder. Choose the _Serato_ folder (usually in your Music folder or at the top of an external drive).");
    }
    let root = volume_root(serato_dir);
    let mut keys: HashSet<String> = HashSet::new();
    {
        let mut stmt = conn.prepare("SELECT path_key FROM tracks WHERE presence='present'")?;
        for k in stmt.query_map([], |r| r.get::<_, String>(0))? {
            keys.insert(k?);
        }
    }
    let order = crate_order(serato_dir);
    let mut files: Vec<PathBuf> = std::fs::read_dir(&sub)?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().and_then(|e| e.to_str()) == Some("crate"))
        .collect();
    files.sort();
    let mut out = vec![];
    for f in files {
        let md = std::fs::metadata(&f)?;
        if md.len() > 64 * 1024 * 1024 {
            continue;
        }
        let stem = f
            .file_stem()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        let list = parse_crate(&std::fs::read(&f)?);
        let mut missing = 0;
        let mut in_lib = 0;
        for p in &list {
            let full = if Path::new(p).is_absolute() {
                PathBuf::from(p)
            } else {
                root.join(p)
            };
            let key = paths::path_key_with(&full.to_string_lossy(), paths::CASE_INSENSITIVE);
            if keys.contains(&key) {
                in_lib += 1;
            } else if !full.exists() {
                missing += 1;
            }
        }
        let parts: Vec<&str> = stem.split("%%").collect();
        out.push(SeratoCrate {
            file: f
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default(),
            path: parts.join(" / "),
            depth: parts.len().saturating_sub(1),
            tracks: list.len(),
            missing,
            in_library: in_lib,
            empty: list.is_empty(),
            not_in_order: order
                .as_ref()
                .map(|o| !o.contains(&crate::text::fold(&stem)))
                .unwrap_or(false),
            modified: md
                .modified()
                .ok()
                .and_then(|m| m.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64),
        });
    }
    let smart = std::fs::read_dir(serato_dir.join("SmartCrates"))
        .map(|d| d.filter_map(|e| e.ok()).count())
        .unwrap_or(0);
    let empty = out.iter().filter(|c| c.empty).count();
    let hidden = out.iter().filter(|c| c.not_in_order).count();
    let with_missing = out.iter().filter(|c| c.missing > 0).count();
    Ok(json!({
        "crates": out, "smart_crates": smart, "empty": empty, "not_in_order": hidden, "with_missing": with_missing,
        "order_file": order.is_some(),
        "note": "Read only: Serato's files were not changed. \"Not in Serato's order list\" is worked out from neworder.pref and may include crates Serato hides or hasn't listed yet."
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_utf16_and_utf8() {
        let s = "[crate]House%%Deep\n";
        let be: Vec<u8> = s.encode_utf16().flat_map(|u| u.to_be_bytes()).collect();
        assert_eq!(decode_text(&be), s);
        let mut le = vec![0xFF, 0xFE];
        le.extend(s.encode_utf16().flat_map(|u| u.to_le_bytes()));
        assert_eq!(decode_text(&le), s);
        assert_eq!(decode_text(s.as_bytes()), s);
    }
}
