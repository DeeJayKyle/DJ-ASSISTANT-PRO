//! Riddim matching: group dancehall and reggae tracks by the riddim (shared
//! instrumental) they are voiced on, with matches the DJ reviews.
//!
//! Evidence, strongest first:
//! * the DJ confirmed it (stored as a review and a "Riddim: Name" tag),
//! * the title names it ("Tune (Diwali Riddim)"),
//! * the album or comment names it (riddim compilations usually do),
//! * a "Riddim: Name" tag already on the track.
//!
//! Possible matches (shown for review, never assumed) are reggae/dancehall
//! tracks with no riddim named whose tempo is close to the group's and whose
//! audio is partly similar to a member's (same instrumental, different voice).
//!
//! Confirming or rejecting changes the catalogue only.
use crate::db::now_ms;
use crate::error::{invalid, Result};
use crate::fpmatch;
use crate::library;
use crate::text::fold;
use rusqlite::{params, Connection};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

pub const TAG_PREFIX: &str = "Riddim: ";

/// The riddim named in a piece of text, e.g. "Sleng Teng Riddim".
pub fn extract(text: &str) -> Option<String> {
    let lower = text.to_lowercase();
    let pos = lower.find("riddim")?;
    let before = &text[..pos];
    // Stop at the nearest separator before the word.
    let start = before
        .rfind(['(', '[', '{', '-', '–', ':', '/', '|', ',', '"'])
        .map(|i| {
            i + before[i..]
                .chars()
                .next()
                .map(|c| c.len_utf8())
                .unwrap_or(1)
        })
        .unwrap_or(0);
    let mut words: Vec<&str> = before[start..].split_whitespace().collect();
    // Drop leading filler ("on the", "pon di", "prod. by X on").
    while let Some(w) = words.first() {
        let f = fold(w);
        if ["on", "pon", "the", "di", "da", "a", "riddim"].contains(&f.as_str()) {
            words.remove(0);
        } else {
            break;
        }
    }
    if words.len() > 5 {
        words = words[words.len() - 5..].to_vec();
    }
    if words.is_empty() {
        return None;
    }
    let name: String = words.join(" ");
    let name = name
        .trim_matches(|c: char| !c.is_alphanumeric())
        .to_string();
    if name.is_empty() {
        None
    } else {
        Some(format!("{name} Riddim"))
    }
}

pub fn key_of(name: &str) -> String {
    let f = fold(name);
    let f = f.strip_suffix(" riddim").unwrap_or(&f);
    f.strip_prefix("the ").unwrap_or(f).trim().to_string()
}

#[derive(Debug, Clone, Serialize)]
pub struct Member {
    pub track: library::TrackRow,
    pub evidence: String,
    pub confirmed: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct Possible {
    pub track: library::TrackRow,
    pub evidence: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct Group {
    pub key: String,
    pub name: String,
    pub members: Vec<Member>,
    pub possible: Vec<Possible>,
}

struct Row {
    id: i64,
    title: String,
    album: String,
    comment: String,
    genre: String,
    bpm: Option<f64>,
    tags: Vec<String>,
}

fn reggae_like(genre: &str) -> bool {
    let g = fold(genre);
    [
        "dancehall",
        "reggae",
        "ragga",
        "soca",
        "bashment",
        "lovers rock",
        "roots",
        "dub",
    ]
    .iter()
    .any(|x| g.contains(x))
}

/// All riddim groups with two or more tracks, by name.
pub fn groups(conn: &Connection, with_possible: bool) -> Result<Vec<Group>> {
    let mut stmt = conn.prepare(
        "SELECT t.id, COALESCE(u.title, t.title, t.file_name), COALESCE(u.album, t.album, ''), COALESCE(t.comment, ''),
                COALESCE(u.genre, t.genre, ''), COALESCE(u.bpm, t.bpm_tag, a.bpm),
                (SELECT GROUP_CONCAT(g.name, char(31)) FROM track_tags tt JOIN tags g ON g.id=tt.tag_id WHERE tt.track_id=t.id)
         FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id LEFT JOIN analysis a ON a.track_id=t.id
         WHERE t.presence='present'",
    )?;
    let rows: Vec<Row> = stmt
        .query_map([], |r| {
            Ok(Row {
                id: r.get(0)?,
                title: r.get(1)?,
                album: r.get(2)?,
                comment: r.get(3)?,
                genre: r.get(4)?,
                bpm: r.get(5)?,
                tags: r
                    .get::<_, Option<String>>(6)?
                    .map(|s| s.split('\u{1f}').map(|x| x.to_string()).collect())
                    .unwrap_or_default(),
            })
        })?
        .collect::<std::result::Result<_, _>>()?;
    let mut reviews: HashMap<(i64, String), (String, String)> = HashMap::new();
    {
        let mut st =
            conn.prepare("SELECT track_id, riddim_key, riddim, decision FROM riddim_reviews")?;
        for r in st.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
            ))
        })? {
            let (id, k, n, d) = r?;
            reviews.insert((id, k), (n, d));
        }
    }
    // key -> (display name, members: id -> (evidence, confirmed))
    let mut by_key: BTreeMap<String, (String, BTreeMap<i64, (String, bool)>)> = BTreeMap::new();
    let mut add = |key: String, name: String, id: i64, ev: &str, confirmed: bool| {
        if key.is_empty() {
            return;
        }
        let e = by_key.entry(key).or_insert_with(|| (name, BTreeMap::new()));
        let m = e.1.entry(id).or_insert((ev.to_string(), confirmed));
        if confirmed {
            *m = (ev.to_string(), true);
        }
    };
    let mut named: HashSet<i64> = HashSet::new();
    for r in &rows {
        let mut found: Vec<(String, &str)> = vec![];
        for t in &r.tags {
            if let Some(n) = t.strip_prefix(TAG_PREFIX) {
                found.push((
                    format!("{} Riddim", n.trim().trim_end_matches(" Riddim")),
                    "tagged",
                ));
            }
        }
        if let Some(n) = extract(&r.title) {
            found.push((n, "named in the title"));
        }
        if let Some(n) = extract(&r.album) {
            found.push((n, "named in the album"));
        }
        if let Some(n) = extract(&r.comment) {
            found.push((n, "named in the comment"));
        }
        for (name, ev) in found {
            let k = key_of(&name);
            match reviews.get(&(r.id, k.clone())).map(|x| x.1.as_str()) {
                Some("rejected") => continue,
                Some("confirmed") => add(k, name, r.id, "confirmed by you", true),
                _ => add(k, name, r.id, ev, false),
            }
            named.insert(r.id);
        }
    }
    for ((id, k), (n, d)) in &reviews {
        if d == "confirmed" {
            add(k.clone(), n.clone(), *id, "confirmed by you", true);
            named.insert(*id);
        }
    }
    let by_id: HashMap<i64, &Row> = rows.iter().map(|r| (r.id, r)).collect();
    let mut out = vec![];
    for (key, (name, members)) in by_key {
        if members.len() < 2 {
            continue;
        }
        let mut possible = vec![];
        if with_possible {
            let bpms: Vec<f64> = members
                .keys()
                .filter_map(|id| by_id.get(id).and_then(|r| r.bpm))
                .collect();
            let mid = if bpms.is_empty() {
                None
            } else {
                let mut b = bpms.clone();
                b.sort_by(|x, y| x.partial_cmp(y).unwrap_or(std::cmp::Ordering::Equal));
                Some(b[b.len() / 2])
            };
            let prints: Vec<Vec<u32>> = members
                .keys()
                .take(6)
                .filter_map(|id| fpmatch::load(conn, *id).ok().flatten())
                .collect();
            if let (Some(mid), false) = (mid, prints.is_empty()) {
                for r in &rows {
                    if named.contains(&r.id) || !reggae_like(&r.genre) {
                        continue;
                    }
                    if reviews.contains_key(&(r.id, key.clone())) {
                        continue;
                    }
                    let Some(b) = r.bpm else { continue };
                    if (b - mid).abs() > 2.0 {
                        continue;
                    }
                    let Some(fp) = fpmatch::load(conn, r.id)? else {
                        continue;
                    };
                    let best = prints
                        .iter()
                        .filter_map(|p| fpmatch::similarity(p, &fp))
                        .fold(0.0f64, f64::max);
                    if best >= 0.68 {
                        if let Ok(d) = library::track_detail(conn, r.id) {
                            possible.push(Possible {
                                track: d.row,
                                evidence: format!("Same tempo ({b:.0} BPM) and audio partly similar to a {name} track ({:.0}%)", best * 100.0),
                            });
                        }
                    }
                    if possible.len() >= 20 {
                        break;
                    }
                }
            }
        }
        let mut ms = vec![];
        for (id, (ev, confirmed)) in members {
            if let Ok(d) = library::track_detail(conn, id) {
                ms.push(Member {
                    track: d.row,
                    evidence: ev,
                    confirmed,
                });
            }
        }
        out.push(Group {
            key,
            name,
            members: ms,
            possible,
        });
    }
    out.sort_by(|a, b| {
        b.members
            .len()
            .cmp(&a.members.len())
            .then(a.name.cmp(&b.name))
    });
    Ok(out)
}

/// Confirm or reject tracks for a riddim. Confirming adds a "Riddim: Name"
/// catalogue tag; rejecting removes it and hides the match.
pub fn review(conn: &Connection, ids: &[i64], name: &str, decision: &str) -> Result<Value> {
    let name = name.trim();
    if name.is_empty() || name.chars().count() > 50 {
        return invalid("give the riddim a name (up to 50 characters)");
    }
    if decision != "confirmed" && decision != "rejected" {
        return invalid("decision must be confirmed or rejected");
    }
    let display = if fold(name).ends_with(" riddim") {
        name.to_string()
    } else {
        format!("{name} Riddim")
    };
    let key = key_of(&display);
    let tag = format!(
        "{TAG_PREFIX}{}",
        display
            .trim_end_matches(" Riddim")
            .trim_end_matches(" riddim")
    );
    for id in ids {
        conn.execute(
            "INSERT INTO riddim_reviews(track_id, riddim_key, riddim, decision, decided_at) VALUES (?1,?2,?3,?4,?5)
             ON CONFLICT(track_id, riddim_key) DO UPDATE SET riddim=excluded.riddim, decision=excluded.decision, decided_at=excluded.decided_at",
            params![id, key, display, decision, now_ms()],
        )?;
    }
    if decision == "confirmed" {
        library::set_tags(conn, ids, std::slice::from_ref(&tag), &[])?;
    } else {
        library::set_tags(conn, ids, &[], std::slice::from_ref(&tag))?;
    }
    Ok(json!({"riddim": display, "tag": tag, "tracks": ids.len(), "decision": decision}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_riddim_names() {
        assert_eq!(
            extract("Tune Up (Diwali Riddim)").as_deref(),
            Some("Diwali Riddim")
        );
        assert_eq!(
            extract("Sleng Teng Riddim").as_deref(),
            Some("Sleng Teng Riddim")
        );
        assert_eq!(
            extract("Song [Prod. X] - Pon Di Bookshelf Riddim").as_deref(),
            Some("Bookshelf Riddim")
        );
        assert_eq!(extract("Just A Song"), None);
        assert_eq!(extract("(Riddim)"), None);
        assert_eq!(key_of("The Bookshelf Riddim"), "bookshelf");
        assert_eq!(key_of("bookshelf riddim"), "bookshelf");
    }
}
