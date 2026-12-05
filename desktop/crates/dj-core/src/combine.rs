//! One suggested outcome per field, from every source that had something to
//! say: this computer's own audio analysis (BPM and key) and each online
//! source the DJ switched on.
//!
//! * Values are compared loosely (see `consensus::vote_key`): "Deep House" =
//!   "deep-house", "2019-05-03" = "2019", 127.9 BPM = 128 BPM, "Am" = "8A".
//! * **Agreed**: every source that answered gives the same value, or a clear
//!   majority does (more than half, and at least two). Dissenters are listed.
//! * **Disagree**: a tie, no clear majority, or this computer's measurement of
//!   the audio contradicts the online majority on BPM or key. Nothing is
//!   suggested; the DJ picks a value (or keeps theirs) under Changes.
//! * **Single**: one source only. It may fill an empty field, never replace
//!   a value the track already has (as in 2.x).
//! * **Local only**: only this computer had an answer, because the online
//!   sources were not asked yet (offline) or had nothing. Kept as an estimate;
//!   no suggestion is made until an online source confirms it.
//!
//! Every outcome is saved in `field_outcomes` with its confidence and the
//! sources behind each candidate value. Suggestions made from outcomes go to
//! review like any other (Changes → Waiting) and can be undone once applied,
//! unless the DJ switched on "Apply agreed online results automatically".
use crate::consensus::{vote_key, Vote};
use crate::db::{self, now_ms};
use crate::error::{invalid, Result};
use crate::suggest;
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use serde_json::{json, Value};

/// The name this computer's own analysis votes under.
pub const LOCAL: &str = "This computer";

/// Fields where this computer's measurement of the audio takes part.
pub const MEASURED: &[&str] = &["bpm", "key"];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Agreed,
    Single,
    Conflict,
    LocalOnly,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Agreed => "agreed",
            Kind::Single => "single",
            Kind::Conflict => "conflict",
            Kind::LocalOnly => "local_only",
        }
    }
}

/// One value and the sources that gave it.
#[derive(Debug, Clone, PartialEq, Serialize, serde::Deserialize)]
pub struct Candidate {
    pub value: String,
    pub sources: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Outcome {
    pub field: String,
    /// The suggested value; None when the sources disagree.
    pub value: Option<String>,
    pub confidence: f64,
    pub kind: Kind,
    /// Sources behind `value` (empty on a conflict).
    pub agree: Vec<String>,
    /// Every value given, most support first.
    pub candidates: Vec<Candidate>,
    /// Agreed by a majority, with at least one source saying otherwise.
    pub disputed: bool,
    /// Whether online sources were asked for this track.
    pub online_checked: bool,
}

impl Outcome {
    /// One plain sentence on how the outcome was reached.
    pub fn evidence(&self) -> String {
        let list = |c: &Candidate| format!("{} said \"{}\"", names(&c.sources), c.value);
        match self.kind {
            Kind::Conflict => format!(
                "The sources disagree: {}.",
                self.candidates.iter().map(list).collect::<Vec<_>>().join("; ")
            ),
            Kind::LocalOnly => format!(
                "Only this computer's analysis so far ({}).{}",
                self.value.as_deref().unwrap_or(""),
                if self.online_checked { " No online source had this track." } else { " Online sources will be checked when you're connected." }
            ),
            _ => {
                let value = self.value.as_deref().unwrap_or("");
                let n = self.candidates.iter().map(|c| c.sources.len()).sum::<usize>();
                let others: Vec<String> = self.candidates.iter().filter(|c| vote_key(&self.field, &c.value) != vote_key(&self.field, value)).map(list).collect();
                format!(
                    "{} of {n} source{} agree on \"{value}\" ({}){}",
                    self.agree.len(),
                    if n == 1 { "" } else { "s" },
                    names(&self.agree),
                    if others.is_empty() { ".".into() } else { format!("; {}.", others.join("; ")) }
                )
            }
        }
    }
}

fn names(v: &[String]) -> String {
    match v.len() {
        0 => String::new(),
        1 => v[0].clone(),
        n => format!("{} and {}", v[..n - 1].join(", "), v[n - 1]),
    }
}

/// How sure a value is that `n` independent sources agree on.
fn base_confidence(n: usize) -> f64 {
    match n {
        0 => 0.0,
        1 => 0.6,
        2 => 0.85,
        3 => 0.95,
        _ => 0.97,
    }
}

/// Groups the votes for one field and decides the outcome.
/// `has_value`: the track already has a value for this field.
pub fn combine(field: &str, votes: &[Vote], has_value: bool, online_checked: bool) -> Option<Outcome> {
    let votes: Vec<&Vote> = votes.iter().filter(|v| v.field == field && !v.value.trim().is_empty()).collect();
    if votes.is_empty() {
        return None;
    }
    // group by comparison key; one vote per source (its first)
    let mut groups: Vec<(String, Vec<&Vote>)> = vec![];
    let mut seen: Vec<&str> = vec![];
    for v in votes {
        if seen.contains(&v.source.as_str()) {
            continue;
        }
        seen.push(&v.source);
        let k = vote_key(field, &v.value);
        match groups.iter_mut().find(|(g, _)| *g == k) {
            Some((_, l)) => l.push(v),
            None => groups.push((k, vec![v])),
        }
    }
    groups.sort_by_key(|g| std::cmp::Reverse(g.1.len()));
    let total: usize = groups.iter().map(|g| g.1.len()).sum();
    let candidates: Vec<Candidate> = groups
        .iter()
        .map(|(k, vs)| {
            // the most common spelling, or the tidy form for numbers and years
            let value = if matches!(field, "year" | "original_year" | "bpm" | "key") {
                k.clone()
            } else {
                let mut sp: Vec<(&str, usize)> = vec![];
                for v in vs {
                    match sp.iter_mut().find(|(s, _)| *s == v.value.trim()) {
                        Some((_, n)) => *n += 1,
                        None => sp.push((v.value.trim(), 1)),
                    }
                }
                sp.sort_by_key(|x| std::cmp::Reverse(x.1));
                sp[0].0.to_string()
            };
            Candidate { value, sources: vs.iter().map(|v| v.source.clone()).collect() }
        })
        .collect();
    let top = &candidates[0];
    let n_top = top.sources.len();
    let second = candidates.get(1).map(|c| c.sources.len()).unwrap_or(0);
    let only_local = candidates.iter().all(|c| c.sources.iter().all(|s| s == LOCAL));
    let mut out = Outcome {
        field: field.into(),
        value: Some(top.value.clone()),
        confidence: 0.0,
        kind: Kind::Agreed,
        agree: top.sources.clone(),
        candidates: candidates.clone(),
        disputed: candidates.len() > 1,
        online_checked,
    };
    if only_local {
        out.kind = Kind::LocalOnly;
        out.confidence = 0.5;
        out.disputed = false;
        return Some(out);
    }
    // the audio measured something else than the online majority: flag it
    let local_dissent = MEASURED.contains(&field) && candidates.iter().skip(1).any(|c| c.sources.iter().any(|s| s == LOCAL));
    let clear_majority = n_top >= 2 && n_top * 2 > total && n_top > second;
    if candidates.len() > 1 && (!clear_majority || local_dissent) {
        out.kind = Kind::Conflict;
        out.value = None;
        out.agree = vec![];
        out.confidence = n_top as f64 / total as f64;
        out.disputed = true;
        return Some(out);
    }
    if n_top == 1 {
        out.kind = Kind::Single;
        out.confidence = if has_value { 0.4 } else { base_confidence(1) };
        return Some(out);
    }
    out.confidence = (base_confidence(n_top) * n_top as f64 / total as f64 * 100.0).round() / 100.0;
    Some(out)
}

/// Saves an outcome and, where it suggests a change, a suggestion for review.
/// Returns the suggestion's id when one is waiting (or was applied).
pub fn record(conn: &Connection, track_id: i64, o: &Outcome, current: Option<&str>) -> Result<Option<i64>> {
    let has_value = current.map(|c| !c.trim().is_empty()).unwrap_or(false);
    let same = |v: &str| current.map(|c| vote_key(&o.field, c) == vote_key(&o.field, v)).unwrap_or(false);
    // an earlier outcome's suggestion that hasn't been decided is replaced
    let old: Option<i64> = conn
        .query_row("SELECT suggestion_id FROM field_outcomes WHERE track_id=?1 AND field=?2", params![track_id, o.field], |r| r.get(0))
        .optional()?
        .flatten();
    let mut suggestion: Option<i64> = None;
    let wants = match (o.kind, o.value.as_deref()) {
        (Kind::Agreed, Some(v)) => !same(v),
        (Kind::Single, Some(v)) => !has_value && !same(v),
        _ => false,
    };
    if wants {
        let v = o.value.as_deref().unwrap_or_default();
        let source = o.agree.join(" + ");
        suggest::insert(conn, track_id, &o.field, current, v, &source, &o.evidence(), o.confidence)?;
        suggestion = conn
            .query_row(
                "SELECT id FROM suggestions WHERE track_id=?1 AND field=?2 AND suggested_value=?3 AND source=?4",
                params![track_id, o.field, v.trim(), source],
                |r| r.get(0),
            )
            .optional()?;
    }
    if let Some(old) = old.filter(|o| Some(*o) != suggestion) {
        conn.execute("DELETE FROM suggestions WHERE id=?1 AND status='pending'", [old])?;
    }
    let sources = json!({"candidates": o.candidates, "agree": o.agree, "disputed": o.disputed});
    conn.execute(
        "INSERT INTO field_outcomes(track_id, field, value, confidence, status, sources_json, online_checked, suggestion_id, current_value, dismissed_at, updated_at)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,NULL,?10)
         ON CONFLICT(track_id, field) DO UPDATE SET value=excluded.value, confidence=excluded.confidence, status=excluded.status,
           sources_json=excluded.sources_json, online_checked=MAX(field_outcomes.online_checked, excluded.online_checked),
           suggestion_id=excluded.suggestion_id, current_value=excluded.current_value,
           dismissed_at=CASE WHEN field_outcomes.sources_json=excluded.sources_json THEN field_outcomes.dismissed_at END,
           updated_at=excluded.updated_at",
        params![track_id, o.field, o.value, o.confidence, o.kind.as_str(), sources.to_string(), o.online_checked, suggestion, current, now_ms()],
    )?;
    // the DJ may let agreed, undisputed results apply by themselves (undoable)
    if let Some(id) = suggestion {
        let pending: bool = conn.query_row("SELECT status='pending' FROM suggestions WHERE id=?1", [id], |r| r.get(0))?;
        if pending && o.kind == Kind::Agreed && !o.disputed && auto_apply(conn)? && o.confidence >= crate::autoprep::min_confidence(conn)? {
            suggest::accept_by(conn, id, None, "auto")?;
        }
    }
    Ok(suggestion)
}

/// "Apply agreed online results automatically" (off by default: everything
/// waits for review).
pub fn auto_apply(conn: &Connection) -> Result<bool> {
    Ok(db::get_setting(conn, "online_auto_apply")?.map(|v| v == "1").unwrap_or(false))
}

#[derive(Debug, Clone, Serialize)]
pub struct SavedOutcome {
    pub track_id: i64,
    pub track: String,
    pub field: String,
    pub value: Option<String>,
    pub current_value: Option<String>,
    pub confidence: f64,
    pub status: String,
    pub candidates: Vec<Candidate>,
    pub agree: Vec<String>,
    pub disputed: bool,
    pub online_checked: bool,
    pub suggestion_id: Option<i64>,
    pub updated_at: i64,
}

fn row(r: &rusqlite::Row) -> rusqlite::Result<SavedOutcome> {
    let s: String = r.get(7)?;
    let v: Value = serde_json::from_str(&s).unwrap_or(Value::Null);
    Ok(SavedOutcome {
        track_id: r.get(0)?,
        track: r.get(1)?,
        field: r.get(2)?,
        value: r.get(3)?,
        current_value: r.get(4)?,
        confidence: r.get(5)?,
        status: r.get(6)?,
        candidates: serde_json::from_value(v["candidates"].clone()).unwrap_or_default(),
        agree: serde_json::from_value(v["agree"].clone()).unwrap_or_default(),
        disputed: v["disputed"].as_bool().unwrap_or(false),
        online_checked: r.get(8)?,
        suggestion_id: r.get(9)?,
        updated_at: r.get(10)?,
    })
}

const SELECT: &str = "SELECT o.track_id, COALESCE(COALESCE(u.artist, t.artist) || ' — ', '') || COALESCE(u.title, t.title, t.file_name), o.field, o.value, o.current_value,
    o.confidence, o.status, o.sources_json, o.online_checked, o.suggestion_id, o.updated_at
    FROM field_outcomes o JOIN tracks t ON t.id=o.track_id LEFT JOIN track_user u ON u.track_id=t.id";

/// Every field the sources disagree on that the DJ hasn't settled yet.
pub fn conflicts(conn: &Connection, limit: i64) -> Result<Vec<SavedOutcome>> {
    let v = conn
        .prepare(&format!("{SELECT} WHERE o.status='conflict' AND o.dismissed_at IS NULL ORDER BY o.updated_at DESC, o.track_id LIMIT ?1"))?
        .query_map([limit.clamp(1, 5000)], row)?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

/// The outcome of every field for one track.
pub fn for_track(conn: &Connection, track_id: i64) -> Result<Vec<SavedOutcome>> {
    let v = conn
        .prepare(&format!("{SELECT} WHERE o.track_id=?1 ORDER BY o.field"))?
        .query_map([track_id], row)?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

pub fn counts(conn: &Connection) -> Result<Value> {
    let mut m = serde_json::Map::new();
    for r in conn
        .prepare("SELECT status, COUNT(*) FROM field_outcomes WHERE dismissed_at IS NULL GROUP BY status")?
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?
    {
        let (k, n) = r?;
        m.insert(k, n.into());
    }
    Ok(Value::Object(m))
}

/// The DJ settles a disagreement by picking one value (any candidate, or
/// their own). It is applied as "by you" and can be undone under Changes.
pub fn choose(conn: &Connection, track_id: i64, field: &str, value: &str) -> Result<i64> {
    let o: Option<(String, Option<String>)> = conn
        .query_row("SELECT sources_json, current_value FROM field_outcomes WHERE track_id=?1 AND field=?2", params![track_id, field], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?;
    let Some((sources, current)) = o else { return invalid("there is no result to settle for this field") };
    if value.trim().is_empty() {
        return invalid("value is empty");
    }
    let v: Value = serde_json::from_str(&sources).unwrap_or(Value::Null);
    let cands: Vec<Candidate> = serde_json::from_value(v["candidates"].clone()).unwrap_or_default();
    let from = cands.iter().find(|c| vote_key(field, &c.value) == vote_key(field, value));
    let source = match from {
        Some(c) => format!("Your choice ({})", c.sources.join(" + ")),
        None => "Your choice".to_string(),
    };
    let evidence = format!(
        "You chose \"{}\" where the sources disagreed: {}.",
        value.trim(),
        cands.iter().map(|c| format!("{} said \"{}\"", names(&c.sources), c.value)).collect::<Vec<_>>().join("; ")
    );
    if current.as_deref().map(|c| vote_key(field, c) == vote_key(field, value)).unwrap_or(false) {
        // keeping what the track already has
        dismiss(conn, track_id, field)?;
        return Ok(0);
    }
    conn.execute(
        "DELETE FROM suggestions WHERE track_id=?1 AND field=?2 AND suggested_value=?3 AND source=?4 AND status<>'accepted'",
        params![track_id, field, value.trim(), source],
    )?;
    suggest::insert(conn, track_id, field, current.as_deref(), value, &source, &evidence, 1.0)?;
    let id: i64 = conn.query_row(
        "SELECT id FROM suggestions WHERE track_id=?1 AND field=?2 AND suggested_value=?3 AND source=?4",
        params![track_id, field, value.trim(), source],
        |r| r.get(0),
    )?;
    suggest::accept_by(conn, id, None, "you")?;
    conn.execute(
        "UPDATE field_outcomes SET dismissed_at=?3, suggestion_id=?4 WHERE track_id=?1 AND field=?2",
        params![track_id, field, now_ms(), id],
    )?;
    Ok(id)
}

/// Keep the track as it is; the disagreement stops being listed (until the
/// sources say something new).
pub fn dismiss(conn: &Connection, track_id: i64, field: &str) -> Result<()> {
    conn.execute("UPDATE field_outcomes SET dismissed_at=?3 WHERE track_id=?1 AND field=?2", params![track_id, field, now_ms()])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(s: &str, f: &str, x: &str) -> Vote {
        Vote { source: s.into(), field: f.into(), value: x.into() }
    }

    #[test]
    fn agreement_gives_one_value_with_sources_and_confidence() {
        let o = combine("genre", &[v("Deezer", "genre", "Deep House"), v("Spotify", "genre", "deep-house"), v("MusicBrainz", "genre", "Deep House")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Agreed);
        assert_eq!(o.value.as_deref(), Some("Deep House"));
        assert_eq!(o.agree, vec!["Deezer", "Spotify", "MusicBrainz"]);
        assert!(!o.disputed);
        assert!((o.confidence - 0.95).abs() < 1e-9);
        assert!(o.evidence().starts_with("3 of 3 sources agree"));
    }

    #[test]
    fn majority_with_a_dissenter_is_kept_but_marked_and_less_sure() {
        let o = combine(
            "genre",
            &[v("Deezer", "genre", "House"), v("Spotify", "genre", "House"), v("Apple Music", "genre", "House"), v("Discogs", "genre", "Techno")],
            true,
            true,
        )
        .unwrap();
        assert_eq!(o.kind, Kind::Agreed);
        assert!(o.disputed);
        assert!(o.confidence < 0.85, "{}", o.confidence);
        assert!(o.evidence().contains("Discogs said \"Techno\""));
    }

    #[test]
    fn disagreements_are_flagged_not_forced() {
        // a tie
        let o = combine("genre", &[v("Deezer", "genre", "House"), v("Spotify", "genre", "Techno")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Conflict);
        assert_eq!(o.value, None);
        assert_eq!(o.candidates.len(), 2);
        // two against one is a majority for text fields…
        let o = combine("year", &[v("A", "year", "2019"), v("B", "year", "2019-05-01"), v("C", "year", "2018")], true, true).unwrap();
        assert_eq!(o.kind, Kind::Agreed);
        assert_eq!(o.value.as_deref(), Some("2019"));
        // …but not when this computer measured something else
        let o = combine("bpm", &[v(LOCAL, "bpm", "64.0"), v("Deezer", "bpm", "128"), v("GetSongBPM", "bpm", "128.1")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Conflict);
        assert!(o.evidence().contains("This computer said \"64\""));
        // no clear majority among many
        let o = combine("record_label", &[v("A", "record_label", "X"), v("B", "record_label", "X"), v("C", "record_label", "Y"), v("D", "record_label", "Z")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Conflict);
    }

    #[test]
    fn local_measurement_and_online_agree_loosely() {
        let o = combine("bpm", &[v(LOCAL, "bpm", "127.96"), v("Deezer", "bpm", "128")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Agreed);
        assert_eq!(o.value.as_deref(), Some("128"));
        let o = combine("key", &[v(LOCAL, "key", "8A"), v("GetSongBPM", "key", "Am"), v("Spotify", "key", "A minor")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Agreed);
        assert_eq!(o.value.as_deref(), Some("8A"));
    }

    #[test]
    fn local_only_and_single_sources() {
        let o = combine("bpm", &[v(LOCAL, "bpm", "124")], false, false).unwrap();
        assert_eq!(o.kind, Kind::LocalOnly);
        assert!(o.evidence().contains("when you're connected"));
        let o = combine("album", &[v("Deezer", "album", "Coastline")], false, true).unwrap();
        assert_eq!(o.kind, Kind::Single);
        assert!((o.confidence - 0.6).abs() < 1e-9);
        assert!(combine("album", &[], false, true).is_none());
    }
}
