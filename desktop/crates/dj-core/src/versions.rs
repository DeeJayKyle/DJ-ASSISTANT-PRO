//! Versions comparison: the clean, explicit, remix, extended (and other)
//! versions of one song, grouped apart from true duplicates.
//!
//! Tracks share a "work" when their normalised artist and title match (the
//! same key the duplicate finder uses). Inside a work, each track gets a
//! version family from its version label (the DJ's own label first, then the
//! one read from the title) and a clean/explicit flag. Two tracks with the same
//! family, detail and flag are copies of the same version, which is a job for
//! the duplicate finder; everything else here is an intentional version.
//!
//! Read only: nothing is changed by this module.
use crate::error::Result;
use crate::library::{self, TrackRow};
use crate::text::{detect_version_labels, fold};
use rusqlite::{params, Connection};
use serde::Serialize;
use std::collections::BTreeMap;

#[derive(Debug, Clone, Serialize)]
pub struct VersionSlot {
    /// Family shown to the DJ: Original, Extended, Remix, Radio edit, ...
    pub family: String,
    /// Remixer or edit name from the title, e.g. "Kaytranada Remix".
    pub detail: Option<String>,
    /// "clean", "explicit" or None (unknown).
    pub clean_explicit: Option<String>,
    pub tracks: Vec<TrackRow>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Work {
    pub key: String,
    pub artist: String,
    pub title: String,
    pub versions: Vec<VersionSlot>,
    /// True when one version has more than one copy (see Duplicates).
    pub has_copies: bool,
}

/// Map a comma-separated version label list to one family.
pub fn family(labels: Option<&str>) -> &'static str {
    let l = labels.unwrap_or("");
    let has = |x: &str| l.split(", ").any(|p| p == x);
    if has("Remix")
        || has("Bootleg")
        || has("Mashup")
        || has("VIP")
        || has("Club Mix")
        || has("Dub")
    {
        "Remix"
    } else if has("Extended") {
        "Extended"
    } else if has("Instrumental") {
        "Instrumental"
    } else if has("Acapella") {
        "Acapella"
    } else if has("Intro") || has("Outro") {
        "DJ intro/outro"
    } else if has("Radio Edit") || has("Edit") {
        "Radio edit / edit"
    } else if has("Live") || has("Acoustic") {
        "Live / acoustic"
    } else if has("Remaster") {
        "Remaster"
    } else {
        "Original"
    }
}

/// The bracketed part of a title that names the version ("Kaytranada Remix").
pub fn detail(title: &str) -> Option<String> {
    let mut segs = vec![];
    let mut depth = 0usize;
    let mut cur = String::new();
    for c in title.chars() {
        match c {
            '(' | '[' | '{' => {
                if depth == 0 {
                    cur.clear();
                }
                depth += 1;
            }
            ')' | ']' | '}' => {
                if depth > 0 {
                    depth -= 1;
                    if depth == 0 {
                        segs.push(cur.trim().to_string());
                    }
                }
            }
            _ if depth > 0 => cur.push(c),
            _ => {}
        }
    }
    segs.into_iter().find(|s| {
        let lbl = detect_version_labels(&format!("({s})"));
        matches!(lbl.as_deref(), Some(l) if l != "Clean" && l != "Explicit")
    })
}

/// Works that have more than one distinct version, alphabetical by artist.
pub fn works(conn: &Connection, text: Option<&str>, limit: usize) -> Result<Vec<Work>> {
    let mut stmt = conn.prepare(
        "SELECT t.work_key, t.id, COALESCE(u.version_label, t.version_hint), COALESCE(u.clean_explicit, t.clean_hint), COALESCE(u.title, t.title, t.file_name)
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id
         WHERE t.presence='present' AND t.work_key IS NOT NULL
           AND t.work_key IN (SELECT work_key FROM tracks WHERE presence='present' AND work_key IS NOT NULL GROUP BY work_key HAVING COUNT(*) > 1)
         ORDER BY t.work_key, t.id",
    )?;
    let rows: Vec<(String, i64, Option<String>, Option<String>, String)> = stmt
        .query_map(params![], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?
        .collect::<std::result::Result<_, _>>()?;
    let needle = text.map(fold).filter(|s| !s.is_empty());
    let mut by_work: BTreeMap<String, Vec<(i64, String, Option<String>, Option<String>)>> =
        BTreeMap::new();
    for (k, id, lbl, ce, title) in rows {
        if let Some(n) = &needle {
            if !k.contains(n.as_str()) {
                continue;
            }
        }
        let fam = family(lbl.as_deref()).to_string();
        let det = if fam == "Original" {
            None
        } else {
            detail(&title)
        };
        by_work.entry(k).or_default().push((id, fam, det, ce));
    }
    let mut out = vec![];
    for (k, members) in by_work {
        let mut slots: BTreeMap<(String, String, String), Vec<i64>> = BTreeMap::new();
        for (id, fam, det, ce) in &members {
            let dk = det.as_deref().map(fold).unwrap_or_default();
            slots
                .entry((fam.clone(), dk, ce.clone().unwrap_or_default()))
                .or_default()
                .push(*id);
        }
        if slots.len() < 2 {
            continue; // one version only: that's the duplicate finder's job
        }
        let has_copies = slots.values().any(|v| v.len() > 1);
        let mut versions = vec![];
        for ((fam, _, ce), ids) in slots {
            let tracks: Vec<TrackRow> = ids
                .iter()
                .filter_map(|id| library::track_detail(conn, *id).ok().map(|d| d.row))
                .collect();
            let det = members
                .iter()
                .find(|m| m.0 == ids[0])
                .and_then(|m| m.2.clone());
            versions.push(VersionSlot {
                family: fam,
                detail: det,
                clean_explicit: if ce.is_empty() { None } else { Some(ce) },
                tracks,
            });
        }
        // Original first, then the rest alphabetically.
        versions.sort_by_key(|v| (v.family != "Original", v.family.clone(), v.detail.clone()));
        let (artist, title) = k.split_once('|').unwrap_or(("", &k));
        let first = versions.first().and_then(|v| v.tracks.first());
        out.push(Work {
            artist: first
                .and_then(|t| t.artist.clone())
                .unwrap_or_else(|| artist.to_string()),
            title: title.to_string(),
            key: k.clone(),
            versions,
            has_copies,
        });
        if out.len() >= limit {
            break;
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn families_and_details() {
        assert_eq!(family(None), "Original");
        assert_eq!(family(Some("Clean")), "Original");
        assert_eq!(family(Some("Extended")), "Extended");
        assert_eq!(family(Some("Clean, Remix")), "Remix");
        assert_eq!(family(Some("Radio Edit")), "Radio edit / edit");
        assert_eq!(
            detail("Sunrise (Kaytranada Remix) [Clean]").as_deref(),
            Some("Kaytranada Remix")
        );
        assert_eq!(detail("Sunrise (Clean)"), None);
        assert_eq!(detail("Sunrise"), None);
    }
}
