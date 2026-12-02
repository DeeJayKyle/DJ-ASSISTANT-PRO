//! Duplicate review helpers: the facts a DJ needs before choosing which copy
//! to keep (quality, crate use, Serato cue points, plays, edits, audio match)
//! and a suggested keeper with its reasons, plus duplicates found by audio
//! fingerprint when names and tags differ.
//!
//! Read only. Removing copies still goes through File changes (preview,
//! holding area, undo), which first merges crates and edits into the kept copy.
use crate::error::{invalid, Result};
use crate::fpmatch;
use crate::library::{self, TrackRow};
use crate::serato_lib;
use rusqlite::{params, Connection};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::Path;

#[derive(Debug, Clone, Serialize)]
pub struct CopyFacts {
    pub track: TrackRow,
    pub sample_rate: Option<i64>,
    pub crates: Vec<String>,
    pub cue_points: Option<usize>,
    pub loops: Option<usize>,
    pub plays: i64,
    pub has_edits: bool,
    pub analysed: bool,
    /// Audio similarity to the first copy in the group (None: not analysed).
    pub audio_vs_first: Option<f64>,
    pub score: i64,
    pub reasons: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Review {
    pub copies: Vec<CopyFacts>,
    pub suggested_keep: Option<i64>,
    pub summary: String,
}

fn facts(conn: &Connection, id: i64, first: Option<i64>, read_cues: bool) -> Result<CopyFacts> {
    let d = library::track_detail(conn, id)?;
    let t = d.row;
    let sample_rate: Option<i64> = conn.query_row(
        "SELECT sample_rate FROM tracks WHERE id=?1",
        params![id],
        |r| r.get(0),
    )?;
    let mut stmt = conn.prepare(
        "SELECT c.name FROM crate_tracks ct JOIN crates c ON c.id=ct.crate_id WHERE ct.track_id=?1 AND ct.mode='include' ORDER BY c.name",
    )?;
    let crates: Vec<String> = stmt
        .query_map(params![id], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?;
    let plays: i64 = conn.query_row(
        "SELECT (SELECT COUNT(*) FROM play_history WHERE track_id=?1) + (SELECT COUNT(*) FROM gig_events WHERE track_id=?1 AND kind='played')",
        params![id],
        |r| r.get(0),
    )?;
    let has_edits: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM track_user WHERE track_id=?1)",
        params![id],
        |r| r.get(0),
    )?;
    let analysed: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM analysis WHERE track_id=?1 AND status='ok')",
        params![id],
        |r| r.get(0),
    )?;
    let (cue_points, loops) = if read_cues && t.status == "ok" && Path::new(&t.path).is_file() {
        let m = serato_lib::read_markers(Path::new(&t.path));
        (Some(m.cues.len()), Some(m.loops.len()))
    } else {
        (None, None)
    };
    let audio_vs_first = match first {
        Some(f) if f != id => fpmatch::compare_tracks(conn, f, id)?,
        _ => None,
    };
    let mut score = 0i64;
    let mut why = vec![];
    if t.status != "ok" {
        score -= 100;
        why.push(format!("file is {}", t.status));
    }
    if t.lossless == Some(true) {
        score += 40;
        why.push("lossless".into());
    } else if let Some(b) = t.bitrate_kbps {
        let s = match b {
            b if b >= 320 => 30,
            b if b >= 256 => 22,
            b if b >= 192 => 12,
            b if b >= 128 => 0,
            _ => -20,
        };
        score += s;
        why.push(format!("{b} kbps"));
    }
    if sample_rate.map(|s| s >= 44_100).unwrap_or(false) {
        score += 2;
    }
    if !crates.is_empty() {
        score += (crates.len() as i64 * 5).min(25);
        why.push(format!(
            "in {} crate{}",
            crates.len(),
            if crates.len() == 1 { "" } else { "s" }
        ));
    }
    if let Some(c) = cue_points.filter(|c| *c > 0) {
        score += (c as i64 * 3).min(24);
        why.push(format!(
            "{c} Serato cue point{}",
            if c == 1 { "" } else { "s" }
        ));
    }
    if plays > 0 {
        score += (plays * 2).min(10);
        why.push(format!("played {plays}×"));
    }
    if has_edits {
        score += 5;
        why.push("has your edits".into());
    }
    Ok(CopyFacts {
        track: t,
        sample_rate,
        crates,
        cue_points,
        loops,
        plays,
        has_edits,
        analysed,
        audio_vs_first,
        score,
        reasons: why,
    })
}

/// Facts for each copy and a suggested keeper. Reads Serato cue points from
/// each file's tags (read only).
pub fn review(conn: &Connection, ids: &[i64]) -> Result<Review> {
    if ids.len() < 2 || ids.len() > 50 {
        return invalid("choose between 2 and 50 copies to compare");
    }
    let first = ids.first().copied();
    let mut copies = vec![];
    for id in ids {
        copies.push(facts(conn, *id, first, true)?);
    }
    let best = copies
        .iter()
        .filter(|c| c.track.status == "ok")
        .max_by(|a, b| a.score.cmp(&b.score).then(b.track.id.cmp(&a.track.id)));
    let suggested_keep = best.map(|b| b.track.id);
    let summary = match best {
        Some(b) => {
            let tie = copies
                .iter()
                .filter(|c| c.track.id != b.track.id && c.score == b.score)
                .count();
            let r = if b.reasons.is_empty() {
                "best overall".to_string()
            } else {
                b.reasons.join(", ")
            };
            if tie > 0 {
                format!("Suggested keep: {} ({r}). Another copy scores the same, so choose whichever you prefer.", b.track.file_name)
            } else {
                format!("Suggested keep: {} ({r}).", b.track.file_name)
            }
        }
        None => "None of these copies can be read right now, so there's no suggestion.".into(),
    };
    Ok(Review {
        copies,
        suggested_keep,
        summary,
    })
}

/// How many sub-fingerprints from the start of each print are indexed.
const INDEX_LEN: usize = 400;

/// Groups of present tracks whose audio fingerprints match even though their
/// names/tags don't put them together. Pairs already linked by `skip` (same
/// exact-hash or metadata group) are left out.
pub fn audio_groups(
    conn: &Connection,
    skip: &[Vec<i64>],
    max_groups: usize,
) -> Result<Vec<(Vec<i64>, f64)>> {
    let mut stmt = conn.prepare(
        "SELECT a.track_id, a.fingerprint, t.work_key FROM analysis a JOIN tracks t ON t.id=a.track_id
         WHERE a.status='ok' AND a.fingerprint IS NOT NULL AND t.presence='present'",
    )?;
    let rows: Vec<(i64, Vec<u32>, Option<String>)> = stmt
        .query_map([], |r| {
            let b: Vec<u8> = r.get(1)?;
            let mut fp = crate::analysis_store::blob_to_fp(&b);
            fp.truncate(INDEX_LEN);
            Ok((r.get(0)?, fp, r.get(2)?))
        })?
        .collect::<std::result::Result<_, _>>()?;
    // Exact 32-bit values recur between encodes of the same audio; index them.
    let mut index: HashMap<u32, Vec<usize>> = HashMap::new();
    for (i, (_, fp, _)) in rows.iter().enumerate() {
        let uniq: HashSet<u32> = fp.iter().copied().collect();
        for v in uniq {
            index.entry(v).or_default().push(i);
        }
    }
    let mut hits: HashMap<(usize, usize), u32> = HashMap::new();
    for list in index.values() {
        if list.len() < 2 || list.len() > 40 {
            continue; // silence and other very common values carry no signal
        }
        for x in 0..list.len() {
            for y in (x + 1)..list.len() {
                *hits.entry((list[x], list[y])).or_default() += 1;
            }
        }
    }
    let linked = |a: i64, b: i64| skip.iter().any(|g| g.contains(&a) && g.contains(&b));
    let mut parent: Vec<usize> = (0..rows.len()).collect();
    fn find(p: &mut [usize], x: usize) -> usize {
        let mut r = x;
        while p[r] != r {
            r = p[r];
        }
        let mut c = x;
        while p[c] != r {
            let n = p[c];
            p[c] = r;
            c = n;
        }
        r
    }
    let mut best_sim: HashMap<usize, f64> = HashMap::new();
    let mut pairs: Vec<_> = hits.into_iter().filter(|(_, n)| *n >= 3).collect();
    pairs.sort();
    for ((i, j), _) in pairs {
        let (a, b) = (&rows[i], &rows[j]);
        if linked(a.0, b.0) || (a.2.is_some() && a.2 == b.2) {
            continue;
        }
        if let Some(s) = fpmatch::similarity(&a.1, &b.1) {
            if s >= fpmatch::SAME_RECORDING {
                let (ri, rj) = (find(&mut parent, i), find(&mut parent, j));
                if ri != rj {
                    parent[rj] = ri;
                }
                let r = find(&mut parent, i);
                let e = best_sim.entry(r).or_insert(1.0);
                *e = e.min(s);
            }
        }
    }
    let mut groups: HashMap<usize, Vec<i64>> = HashMap::new();
    for (i, row) in rows.iter().enumerate() {
        let r = find(&mut parent, i);
        groups.entry(r).or_default().push(row.0);
    }
    let mut out: Vec<(Vec<i64>, f64)> = groups
        .into_iter()
        .filter(|(_, v)| v.len() > 1)
        .map(|(r, mut v)| {
            v.sort_unstable();
            let s = best_sim.get(&r).copied().unwrap_or(fpmatch::SAME_RECORDING);
            (v, s)
        })
        .collect();
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out.truncate(max_groups);
    Ok(out)
}
