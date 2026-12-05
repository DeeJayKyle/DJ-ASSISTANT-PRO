//! One-button online analysis, as in 2.x (`consensus.dart`): the online
//! analysers the DJ switched on are asked about each track, each casts a
//! vote per field (genre, year, album, label), and the value most of them
//! agree on wins.
//!
//! * values are compared loosely ("Deep House" = "deep-house", "2019-05-03"
//!   = "2019"), and the most common one wins;
//! * a tie at the top decides nothing (the file keeps what it has);
//! * a value only one analyser gave fills an empty field but never replaces
//!   an existing one; replacing needs at least two analysers agreeing.
//!
//! Fast analysers are asked first and slower ones only while a field is
//! still undecided; tracks of one album share one set of answers (kept 90
//! days); 12 tracks are looked up at once.
use crate::db::now_ms;
use crate::error::Result;
use crate::online::{CatalogMatch, MbRecording, Online, Secrets};
use crate::suggest;
use crate::text::{base_artist, base_title, fold};
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::{Arc, Mutex};

pub const VOTE_FIELDS: &[&str] = &["genre", "year", "album", "record_label", "bpm", "key"];

/// Fields every track of one album shares (answers are reused across it).
pub const ALBUM_FIELDS: &[&str] = &["genre", "year", "album", "record_label"];

/// Whether an error from an online source means there is no connection
/// (as opposed to the service answering with a problem).
pub fn is_offline_error(e: &str) -> bool {
    let e = e.to_ascii_lowercase();
    ["network error", "timed out", "timeout", "dns", "connection refused", "connection reset", "no route", "unreachable", "failed to lookup", "connect"]
        .iter()
        .any(|k| e.contains(k))
}

#[derive(Debug, Clone, PartialEq)]
pub struct Vote {
    pub source: String,
    pub field: String,
    pub value: String,
}

fn vote(source: &str, field: &str, value: impl Into<String>) -> Vote {
    Vote { source: source.into(), field: field.into(), value: value.into() }
}

#[derive(Debug, Clone)]
pub struct Verdict {
    pub field: String,
    pub value: String,
    pub agree: Vec<String>,
    pub total: usize,
    pub votes: Vec<Vote>,
}

impl Verdict {
    pub fn evidence(&self) -> String {
        let others: Vec<String> = self
            .votes
            .iter()
            .filter(|v| !self.agree.contains(&v.source))
            .map(|v| format!("{} said \"{}\"", v.source, v.value))
            .collect();
        format!(
            "{} of {} online analysers agree on \"{}\" ({}){}",
            self.agree.len(),
            self.total,
            self.value,
            self.agree.join(", "),
            if others.is_empty() { ".".to_string() } else { format!("; {}.", others.join("; ")) }
        )
    }
}

fn words(x: &str) -> String {
    x.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn genre_key(g: &str) -> String {
    words(&fold(g).replace(['-', '/', '&', '_'], " "))
}

/// The comparison key for a voted value.
pub fn vote_key(field: &str, v: &str) -> String {
    let f = fold(v);
    match field {
        "genre" => genre_key(v),
        "bpm" => match v.trim().parse::<f64>() {
            Ok(b) if b > 0.0 => format!("{}", b.round() as i64),
            _ => words(&f),
        },
        "key" => crate::analysis::normalize_key(v).unwrap_or_else(|| words(&f)),
        "year" | "original_year" => {
            let b = v.as_bytes();
            (0..b.len().saturating_sub(3))
                .find(|&i| b[i..i + 4].iter().all(|c| c.is_ascii_digit()))
                .map(|i| v[i..i + 4].to_string())
                .unwrap_or(f)
        }
        "record_label" => {
            let mut l = words(&f);
            for _ in 0..2 {
                for suf in [" records", " recordings", " music", " ltd.", " ltd", " limited", " label", " inc.", " inc"] {
                    if let Some(s) = l.strip_suffix(suf) {
                        l = s.trim_end().to_string();
                        break;
                    }
                }
            }
            l
        }
        _ => words(&f),
    }
}

fn junk_genre(g: &str) -> bool {
    ["", "music", "other", "unknown", "misc", "various"].contains(&genre_key(g).as_str())
}

/// The majority decision for one field, or None.
pub fn decide(field: &str, votes: &[Vote], has_value: bool) -> Option<Verdict> {
    if votes.is_empty() {
        return None;
    }
    let mut groups: Vec<(String, Vec<&Vote>)> = vec![];
    for v in votes {
        let k = vote_key(field, &v.value);
        match groups.iter_mut().find(|(g, _)| *g == k) {
            Some((_, l)) => l.push(v),
            None => groups.push((k, vec![v])),
        }
    }
    groups.sort_by(|a, b| b.1.len().cmp(&a.1.len()));
    let top = &groups[0].1;
    if groups.len() > 1 && groups[1].1.len() == top.len() {
        return None; // tie
    }
    if top.len() < 2 && has_value {
        return None;
    }
    let mut spellings: Vec<(String, usize)> = vec![];
    for v in top {
        match spellings.iter_mut().find(|(s, _)| *s == v.value) {
            Some((_, n)) => *n += 1,
            None => spellings.push((v.value.clone(), 1)),
        }
    }
    spellings.sort_by(|a, b| b.1.cmp(&a.1));
    let value = spellings[0].0.clone();
    Some(Verdict {
        field: field.into(),
        value: if field == "year" { vote_key("year", &value) } else { value },
        agree: top.iter().map(|v| v.source.clone()).collect(),
        total: votes.len(),
        votes: votes.to_vec(),
    })
}

fn year(date: &Option<String>) -> Option<i64> {
    let y: i64 = date.as_deref()?.get(..4)?.parse().ok()?;
    (1900..=2100).contains(&y).then_some(y)
}

#[derive(Debug, Clone)]
struct Track {
    artist: String,
    title: String,
    duration_ms: Option<i64>,
    current: HashMap<&'static str, Option<String>>,
    /// This computer's own measurement of the audio: (BPM, Camelot key).
    local: (Option<f64>, Option<String>),
}

fn load(conn: &Connection, id: i64) -> Result<Option<Track>> {
    let r = conn
        .query_row(
            "SELECT COALESCE(u.title,t.title), COALESCE(u.artist,t.artist), COALESCE(u.album,t.album), COALESCE(u.genre,t.genre), \
             COALESCE(u.year,t.year), COALESCE(u.record_label,t.label), t.duration_ms, COALESCE(u.bpm,t.bpm_tag), keynorm(COALESCE(u.musical_key,t.key_tag)), \
             a.bpm, a.camelot FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id LEFT JOIN analysis a ON a.track_id=t.id WHERE t.id=?1",
            [id],
            |r| {
                Ok((
                    r.get::<_, Option<String>>(0)?,
                    r.get::<_, Option<String>>(1)?,
                    r.get::<_, Option<String>>(2)?,
                    r.get::<_, Option<String>>(3)?,
                    r.get::<_, Option<i64>>(4)?,
                    r.get::<_, Option<String>>(5)?,
                    r.get::<_, Option<i64>>(6)?,
                    r.get::<_, Option<f64>>(7)?,
                    r.get::<_, Option<String>>(8)?,
                    r.get::<_, Option<f64>>(9)?,
                    r.get::<_, Option<String>>(10)?,
                ))
            },
        )
        .optional()?;
    let Some((title, artist, album, genre, yr, label, dur, bpm, key, a_bpm, a_key)) = r else { return Ok(None) };
    let (Some(a), Some(t)) = (artist.filter(|s| !s.trim().is_empty()), title.filter(|s| !s.trim().is_empty())) else {
        return Ok(None);
    };
    let mut current = HashMap::new();
    current.insert("genre", genre);
    current.insert("year", yr.map(|y| y.to_string()));
    current.insert("album", album);
    current.insert("record_label", label);
    current.insert("bpm", bpm.map(crate::file_sync::num_text));
    current.insert("key", key);
    let local = (a_bpm.filter(|b| *b > 0.0), a_key.filter(|k| !k.trim().is_empty()));
    Ok(Some(Track { artist: a, title: t, duration_ms: dur, current, local }))
}

/// The analysers the DJ switched on (and gave a key, where one is needed).
pub fn active_analysers(conn: &Connection, secrets: &dyn Secrets, one_tagger: bool) -> Result<Vec<String>> {
    let on = |s: &str| suggest::service_enabled(conn, s);
    let mut out = vec![];
    if on("musicbrainz")? {
        out.push("MusicBrainz".into());
    }
    if on("catalogs")? {
        out.push("Deezer".into());
        out.push("Apple Music".into());
    }
    if on("spotify")? && secrets.get("spotify").is_some() {
        out.push("Spotify".into());
    }
    if on("youtube")? && secrets.get("youtube").is_some() {
        out.push("YouTube Music".into());
    }
    if on("discogs")? && secrets.get("discogs").is_some() {
        out.push("Discogs".into());
    }
    if on("getsongbpm")? && secrets.get("getsongbpm").is_some() {
        out.push("GetSongBPM".into());
    }
    if one_tagger {
        out.push("OneTagger".into());
    }
    Ok(out)
}

fn same_recording<'a>(t: &Track, found: &'a [CatalogMatch]) -> Vec<&'a CatalogMatch> {
    let (wt, wa) = (base_title(&t.title), base_artist(&t.artist));
    let mut best: BTreeMap<&str, (&CatalogMatch, i64)> = BTreeMap::new();
    for m in found {
        if base_title(&m.title) != wt || base_artist(&m.artist) != wa {
            continue;
        }
        let d = match (t.duration_ms, m.duration_ms) {
            (Some(a), Some(b)) => (a - b).abs(),
            _ => 5000,
        };
        if d > 10_000 {
            continue; // another version
        }
        if best.get(m.source.as_str()).map(|b| d < b.1).unwrap_or(true) {
            best.insert(&m.source, (m, d));
        }
    }
    best.into_values().map(|b| b.0).collect()
}

fn catalog_votes(t: &Track, found: &[CatalogMatch]) -> Vec<Vote> {
    let mut out = vec![];
    for m in same_recording(t, found) {
        if let Some(g) = m.genres.first().filter(|g| !junk_genre(g)) {
            out.push(vote(&m.source, "genre", g.trim()));
        }
        if let Some(y) = year(&m.release_date) {
            out.push(vote(&m.source, "year", y.to_string()));
        }
        if let Some(a) = m.album.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            out.push(vote(&m.source, "album", a));
        }
        if let Some(l) = m.label.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            out.push(vote(&m.source, "record_label", l));
        }
        if let Some(b) = m.bpm.and_then(|b| suggest::catalog_bpm(b, t.local.0)) {
            out.push(vote(&m.source, "bpm", crate::file_sync::num_text(b.0)));
        }
        if let Some(k) = m.key.as_deref().and_then(crate::analysis::normalize_key) {
            out.push(vote(&m.source, "key", k));
        }
    }
    out
}

/// This computer's own measurement, as votes beside the online sources.
fn local_votes(t: &Track) -> Vec<Vote> {
    let mut out = vec![];
    if let Some(b) = t.local.0 {
        out.push(vote(crate::combine::LOCAL, "bpm", crate::file_sync::num_text((b * 100.0).round() / 100.0)));
    }
    if let Some(k) = t.local.1.as_deref().and_then(crate::analysis::normalize_key) {
        out.push(vote(crate::combine::LOCAL, "key", k));
    }
    out
}

fn musicbrainz_votes(t: &Track, recs: &[MbRecording]) -> Vec<Vote> {
    let (wt, wa) = (base_title(&t.title), base_artist(&t.artist));
    for m in recs {
        if m.score < 80.0 || base_title(&m.title) != wt || base_artist(&m.artist) != wa {
            continue;
        }
        if let (Some(a), Some(b)) = (t.duration_ms, m.length_ms) {
            if (a - b).abs() > 15_000 {
                continue;
            }
        }
        let mut out = vec![];
        if let Some(g) = m.tags.first().filter(|g| !junk_genre(g)) {
            out.push(vote("MusicBrainz", "genre", g.trim()));
        }
        if let Some(y) = year(&m.first_release_date) {
            out.push(vote("MusicBrainz", "year", y.to_string()));
        }
        if let Some(a) = m.release_title.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            out.push(vote("MusicBrainz", "album", a));
        }
        if let Some(l) = m.label.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            out.push(vote("MusicBrainz", "record_label", l));
        }
        return out;
    }
    vec![]
}

/// The fields each analyser can give.
fn source_fields(name: &str) -> &'static [&'static str] {
    match name {
        "Apple Music" => &["genre", "year", "album"],
        "Spotify" => &["genre", "year", "album", "bpm", "key"],
        "Deezer" => &["genre", "year", "album", "record_label", "bpm"],
        "YouTube Music" => &["year", "album", "record_label"],
        "GetSongBPM" => &["bpm", "key"],
        "OneTagger" => VOTE_FIELDS,
        _ => ALBUM_FIELDS,
    }
}

fn outcome(groups: &BTreeMap<String, usize>, has_value: bool, cur_key: Option<&str>) -> Option<String> {
    if groups.is_empty() {
        return None;
    }
    let mut ranked: Vec<(&String, &usize)> = groups.iter().collect();
    ranked.sort_by(|a, b| b.1.cmp(a.1));
    let top = ranked[0];
    if ranked.len() > 1 && ranked[1].1 == top.1 {
        return None;
    }
    if *top.1 < 2 && has_value {
        return None;
    }
    (Some(top.0.as_str()) != cur_key).then(|| top.0.clone())
}

/// Whether the votes so far settle `field` so slower analysers can be
/// skipped: no combination of remaining votes would change what is applied,
/// or two agree and none disagrees.
pub fn settled(field: &str, votes: &[Vote], current: Option<&str>, remaining: usize) -> bool {
    if remaining == 0 {
        return true;
    }
    let has_value = current.map(|c| !c.trim().is_empty()).unwrap_or(false);
    let cur_key = if has_value { current.map(|c| vote_key(field, c)) } else { None };
    let mut groups: BTreeMap<String, usize> = BTreeMap::new();
    for v in votes.iter().filter(|v| v.field == field) {
        *groups.entry(vote_key(field, &v.value)).or_default() += 1;
    }
    if groups.len() == 1 && *groups.values().next().unwrap() >= 2 {
        return true;
    }
    let now = outcome(&groups, has_value, cur_key.as_deref());
    let mut keys: HashSet<String> = groups.keys().cloned().collect();
    if let Some(c) = &cur_key {
        keys.insert(c.clone());
    }
    keys.insert("\u{0}new".into());
    for x in keys {
        for j in 1..=remaining {
            let mut g = groups.clone();
            *g.entry(x.clone()).or_default() += j;
            if outcome(&g, has_value, cur_key.as_deref()) != now {
                return false;
            }
        }
    }
    true
}

fn album_key(artist: &str, album: Option<&str>) -> Option<String> {
    let album = album.filter(|a| !a.trim().is_empty())?;
    let (a, b) = (base_artist(artist), vote_key("album", album));
    (!a.is_empty() && !b.is_empty()).then(|| format!("{a}\u{1}{b}"))
}

#[derive(Debug, Default, Clone, serde::Serialize)]
pub struct ConsensusResult {
    pub tracks: usize,
    pub changed: usize,
    pub fields: usize,
    pub no_match: usize,
    pub album_hits: usize,
    pub skipped_asks: usize,
    pub errors: Vec<String>,
    /// Fields where the sources disagreed (flagged for the DJ).
    pub conflicts: usize,
    /// Tracks whose online check waits for a connection.
    pub queued: usize,
    /// No connection was found during the run.
    pub offline: bool,
}

#[derive(Clone, Copy)]
enum Src {
    Deezer,
    Catalogs,
    Spotify,
    MusicBrainz,
    Discogs,
    YouTube,
    Apple,
    GetSongBpm,
}

impl Src {
    fn names(self) -> &'static [&'static str] {
        match self {
            Src::Deezer => &["Deezer"],
            Src::Catalogs => &["Deezer", "Apple Music"],
            Src::Spotify => &["Spotify"],
            Src::MusicBrainz => &["MusicBrainz"],
            Src::Discogs => &["Discogs"],
            Src::YouTube => &["YouTube Music"],
            Src::Apple => &["Apple Music"],
            Src::GetSongBpm => &["GetSongBPM"],
        }
    }
    fn fields(self) -> HashSet<&'static str> {
        self.names().iter().flat_map(|n| source_fields(n).iter().copied()).collect()
    }
}

struct Run<'a> {
    online: &'a dyn Online,
    spotify: Option<String>,
    discogs: Option<String>,
    getsongbpm: Option<String>,
    youtube_key: Option<String>,
    youtube: Mutex<bool>,
    tiers: Vec<Vec<Src>>,
    use_saved: bool,
    albums: Mutex<HashMap<String, Vec<Vote>>>,
    album_locks: Mutex<HashMap<String, Arc<Mutex<()>>>>,
    hits: Mutex<usize>,
    skipped: Mutex<usize>,
}

impl Run<'_> {
    fn ask(&self, s: Src, t: &Track) -> std::result::Result<Vec<Vote>, String> {
        let o = self.online;
        Ok(match s {
            Src::Deezer => catalog_votes(t, &o.deezer_lookup(&t.artist, &t.title)?),
            Src::Catalogs => catalog_votes(t, &o.catalog_lookup(&t.artist, &t.title)?),
            Src::Apple => catalog_votes(t, &o.apple_lookup(&t.artist, &t.title)?),
            Src::Spotify => catalog_votes(t, &o.spotify_lookup(self.spotify.as_deref().unwrap_or(""), &t.artist, &t.title)?),
            Src::Discogs => catalog_votes(t, &o.discogs_lookup(self.discogs.as_deref().unwrap_or(""), &t.artist, &t.title)?),
            Src::MusicBrainz => musicbrainz_votes(t, &o.musicbrainz_recordings(&t.artist, &t.title)?),
            Src::GetSongBpm => catalog_votes(t, &o.getsongbpm_lookup(self.getsongbpm.as_deref().unwrap_or(""), &t.artist, &t.title)?),
            Src::YouTube => {
                if !*self.youtube.lock().unwrap() {
                    return Ok(vec![]);
                }
                catalog_votes(t, &o.youtube_lookup(self.youtube_key.as_deref().unwrap_or(""), &t.artist, &t.title)?)
            }
        })
    }

    fn saved_album(&self, conn: &Mutex<Connection>, key: &str) -> Option<Vec<Vote>> {
        if let Some(v) = self.albums.lock().unwrap().get(key) {
            return Some(v.clone());
        }
        if !self.use_saved {
            return None;
        }
        let c = conn.lock().unwrap();
        let raw: Option<String> = c
            .query_row(
                "SELECT votes_json FROM online_album_votes WHERE album_key=?1 AND saved_at>?2",
                params![key, now_ms() - 90 * 24 * 3600 * 1000],
                |r| r.get(0),
            )
            .optional()
            .ok()
            .flatten();
        let v: Vec<(String, String, String)> = serde_json::from_str(&raw?).ok()?;
        let votes: Vec<Vote> = v.into_iter().map(|(s, f, x)| Vote { source: s, field: f, value: x }).collect();
        self.albums.lock().unwrap().insert(key.into(), votes.clone());
        Some(votes)
    }

    fn put_album(&self, conn: &Mutex<Connection>, key: &str, album: &str, votes: &[Vote]) {
        let want = vote_key("album", album);
        let found: HashSet<&str> = votes
            .iter()
            .filter(|v| v.field == "album" && v.source != "OneTagger" && vote_key("album", &v.value) == want)
            .map(|v| v.source.as_str())
            .collect();
        let keep: Vec<Vote> = votes
            .iter()
            .filter(|v| found.contains(v.source.as_str()) && ALBUM_FIELDS.contains(&v.field.as_str()))
            .cloned()
            .collect();
        if keep.is_empty() {
            return;
        }
        let json: Vec<(String, String, String)> = keep.iter().map(|v| (v.source.clone(), v.field.clone(), v.value.clone())).collect();
        self.albums.lock().unwrap().insert(key.into(), keep);
        let _ = conn.lock().unwrap().execute(
            "INSERT OR REPLACE INTO online_album_votes(album_key, votes_json, saved_at) VALUES (?1,?2,?3)",
            params![key, serde_json::to_string(&json).unwrap_or_default(), now_ms()],
        );
    }

    fn collect(&self, conn: &Mutex<Connection>, t: &Track, one_tagger: Option<&BTreeMap<String, String>>) -> (Vec<Vote>, Vec<String>) {
        let mut votes = local_votes(t);
        let mut errors = vec![];
        if let Some(ot) = one_tagger {
            for f in VOTE_FIELDS {
                let Some(v) = ot.get(*f).filter(|v| !v.trim().is_empty()) else { continue };
                if *f == "genre" && junk_genre(v) {
                    continue;
                }
                votes.push(vote("OneTagger", f, if *f == "year" { vote_key("year", v) } else { v.clone() }));
            }
        }
        let mut answered: HashSet<String> = HashSet::new();
        // an album answer covers only album-wide fields: reuse it when the
        // track's BPM and key don't need the same sources
        let measured_open = t.current["bpm"].is_none() || t.current["key"].is_none();
        if let Some(k) = album_key(&t.artist, t.current["album"].as_deref()).filter(|_| !measured_open) {
            if let Some(known) = self.saved_album(conn, &k) {
                *self.hits.lock().unwrap() += 1;
                answered.extend(known.iter().map(|v| v.source.clone()));
                votes.extend(known);
            }
        }
        for i in 0..self.tiers.len() {
            let todo: Vec<Src> = self.tiers[i].iter().copied().filter(|s| !s.names().iter().all(|n| answered.contains(*n))).collect();
            if todo.is_empty() {
                continue;
            }
            let mut open: HashSet<&str> = HashSet::new();
            for f in VOTE_FIELDS {
                let mut remaining = 0;
                for tier in &self.tiers[i..] {
                    for s in tier {
                        if !s.fields().contains(f) {
                            continue;
                        }
                        remaining += s.names().iter().filter(|n| !answered.contains(**n)).count();
                    }
                }
                if !settled(f, &votes, t.current[f].as_deref(), remaining) {
                    open.insert(f);
                }
            }
            let asking: Vec<Src> = todo.iter().copied().filter(|s| s.fields().iter().any(|f| open.contains(f))).collect();
            *self.skipped.lock().unwrap() += todo.len() - asking.len();
            if open.is_empty() {
                *self.skipped.lock().unwrap() += self.tiers[i + 1..].iter().map(|t| t.len()).sum::<usize>();
                break;
            }
            let results: Vec<(Src, std::result::Result<Vec<Vote>, String>)> = std::thread::scope(|sc| {
                let hs: Vec<_> = asking.iter().map(|&s| (s, sc.spawn(move || self.ask(s, t)))).collect();
                hs.into_iter().map(|(s, h)| (s, h.join().unwrap_or_else(|_| Err("failed".into())))).collect()
            });
            for (s, r) in results {
                match r {
                    Ok(v) => votes.extend(v),
                    Err(e) => {
                        let name = s.names().join(" & ");
                        if name.starts_with("YouTube") && e.contains("quota") {
                            *self.youtube.lock().unwrap() = false;
                        }
                        errors.push(format!("{name}: {e}"));
                    }
                }
            }
            for s in todo {
                answered.extend(s.names().iter().map(|n| n.to_string()));
            }
        }
        (votes, errors)
    }
}

/// Applies a verdict: recorded under Changes (source: the agreeing
/// analysers) and accepted at once. Returns true when the value changed.
pub fn apply_verdict(conn: &Connection, track_id: i64, v: &Verdict, current: Option<&str>) -> Result<bool> {
    if current.map(|c| vote_key(&v.field, c) == vote_key(&v.field, &v.value)).unwrap_or(false) {
        return Ok(false);
    }
    let source = v.agree.join(" + ");
    suggest::insert(conn, track_id, &v.field, current, &v.value, &source, &v.evidence(), v.agree.len() as f64 / v.total as f64)?;
    let id: Option<i64> = conn
        .query_row(
            "SELECT id FROM suggestions WHERE track_id=?1 AND field=?2 AND suggested_value=?3 AND source=?4 AND status='pending'",
            params![track_id, v.field, v.value, source],
            |r| r.get(0),
        )
        .optional()?;
    let Some(id) = id else { return Ok(false) };
    suggest::accept_by(conn, id, None, "auto")?;
    Ok(true)
}

/// Puts tracks on the list of online checks that wait for a connection.
pub fn queue_online(conn: &Connection, ids: &[i64], reason: &str) -> Result<usize> {
    let mut n = 0;
    for id in ids {
        n += conn.execute(
            "INSERT INTO online_queue(track_id, queued_at, reason, attempts) VALUES (?1, ?2, ?3, 0)
             ON CONFLICT(track_id) DO UPDATE SET reason=excluded.reason, attempts=online_queue.attempts+1",
            params![id, now_ms(), reason],
        )?;
    }
    Ok(n)
}

/// Tracks still waiting for their online check (present on disk).
pub fn queued_ids(conn: &Connection) -> Result<Vec<i64>> {
    let v = conn
        .prepare("SELECT q.track_id FROM online_queue q JOIN tracks t ON t.id=q.track_id WHERE t.presence='present' AND t.removed_at IS NULL ORDER BY q.queued_at, q.track_id")?
        .query_map([], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?;
    Ok(v)
}

pub fn queue_status(conn: &Connection) -> Result<serde_json::Value> {
    let (n, oldest): (i64, Option<i64>) = conn.query_row("SELECT COUNT(*), MIN(queued_at) FROM online_queue", [], |r| Ok((r.get(0)?, r.get(1)?)))?;
    let last = crate::db::get_setting(conn, "online_queue_last_try")?.and_then(|v| v.parse::<i64>().ok());
    Ok(serde_json::json!({"queued": n, "oldest": oldest, "last_try": last}))
}

/// Saves this computer's own BPM/key for tracks whose online check has to
/// wait, so every track has a (local) result straight away.
fn record_local_only(conn: &Connection, ids: &[i64]) -> Result<()> {
    for id in ids {
        let Some(t) = load(conn, *id)? else { continue };
        let votes = local_votes(&t);
        for f in crate::combine::MEASURED {
            let cur = t.current[f].as_deref();
            if let Some(o) = crate::combine::combine(f, &votes, cur.is_some(), false) {
                crate::combine::record(conn, *id, &o, cur)?;
            }
        }
    }
    Ok(())
}

/// Runs the analysers on `ids` and combines their answers with this
/// computer's own analysis into one outcome per field (combine.rs): agreed
/// values become suggestions for review, disagreements are flagged.
/// Every finished track is remembered (catalog_checked), so a cancelled run
/// resumes. Without a connection the tracks keep their local results and are
/// queued (online_queue); `retry_online_queue` checks them once reconnected.
#[allow(clippy::too_many_arguments)]
pub fn analyse_online(
    conn: &Mutex<Connection>,
    online: &dyn Online,
    secrets: &dyn Secrets,
    ids: &[i64],
    one_tagger: &HashMap<i64, BTreeMap<String, String>>,
    reuse_albums: bool,
    ctl: &crate::scanner::ScanControl,
    tick: &(dyn Fn(bool, &str) + Sync),
) -> Result<ConsensusResult> {
    let (spotify, discogs, yt, gsb, catalogs, mb) = {
        let c = conn.lock().unwrap();
        c.execute_batch("CREATE TABLE IF NOT EXISTS online_album_votes (album_key TEXT PRIMARY KEY, votes_json TEXT NOT NULL, saved_at INTEGER NOT NULL)")?;
        let on = |s: &str| suggest::service_enabled(&c, s);
        (
            if on("spotify")? { secrets.get("spotify") } else { None },
            if on("discogs")? { secrets.get("discogs") } else { None },
            if on("youtube")? { secrets.get("youtube") } else { None },
            if on("getsongbpm")? { secrets.get("getsongbpm") } else { None },
            on("catalogs")?,
            on("musicbrainz")?,
        )
    };
    // no connection at all: keep the local results, check online later
    if !online.reachable() {
        let c = conn.lock().unwrap();
        record_local_only(&c, ids)?;
        let queued = queue_online(&c, ids, "offline")?;
        for _ in ids {
            tick(true, "Offline: online checks will run when you're connected");
        }
        return Ok(ConsensusResult { tracks: ids.len(), queued, offline: true, ..Default::default() });
    }
    let split = catalogs && online.separate_catalogs();
    let mut tiers: Vec<Vec<Src>> = vec![];
    let mut first = vec![];
    if catalogs {
        first.push(if split { Src::Deezer } else { Src::Catalogs });
    }
    if spotify.is_some() {
        first.push(Src::Spotify);
    }
    tiers.push(first);
    if mb {
        tiers.push(vec![Src::MusicBrainz]);
    }
    if gsb.is_some() {
        tiers.push(vec![Src::GetSongBpm]);
    }
    if discogs.is_some() {
        tiers.push(vec![Src::Discogs]);
    }
    if yt.is_some() {
        tiers.push(vec![Src::YouTube]);
    }
    if split {
        tiers.push(vec![Src::Apple]);
    }
    let run = Run {
        online,
        spotify,
        discogs,
        getsongbpm: gsb,
        youtube_key: yt,
        youtube: Mutex::new(true),
        tiers,
        use_saved: reuse_albums,
        albums: Mutex::new(HashMap::new()),
        album_locks: Mutex::new(HashMap::new()),
        hits: Mutex::new(0),
        skipped: Mutex::new(0),
    };
    let res = Mutex::new(ConsensusResult::default());
    let next = Mutex::new(0usize);
    let done = Mutex::new(0usize);
    // tracks in a row that found no connection; after 3 the rest are queued
    let offline_streak = Mutex::new(0usize);
    let one = |id: i64| -> Result<()> {
        let t = load(&conn.lock().unwrap(), id)?;
        let Some(t) = t else {
            tick(false, "");
            return Ok(());
        };
        if *offline_streak.lock().unwrap() >= 3 {
            let c = conn.lock().unwrap();
            record_local_only(&c, &[id])?;
            queue_online(&c, &[id], "offline")?;
            drop(c);
            let mut r = res.lock().unwrap();
            r.tracks += 1;
            r.queued += 1;
            r.offline = true;
            drop(r);
            tick(true, &format!("Offline: {} - {} waits for its online check", t.artist, t.title));
            return Ok(());
        }
        let akey = album_key(&t.artist, t.current["album"].as_deref());
        let lock = akey.as_ref().map(|k| run.album_locks.lock().unwrap().entry(k.clone()).or_default().clone());
        let _g = lock.as_ref().map(|l| l.lock().unwrap());
        let (votes, errors) = run.collect(conn, &t, one_tagger.get(&id));
        let online_votes = votes.iter().any(|v| v.source != crate::combine::LOCAL);
        let no_connection = !online_votes && !errors.is_empty() && errors.iter().all(|e| is_offline_error(e));
        {
            let mut r = res.lock().unwrap();
            for e in &errors {
                if !r.errors.contains(e) {
                    r.errors.push(e.clone());
                }
            }
            r.tracks += 1;
        }
        if no_connection {
            *offline_streak.lock().unwrap() += 1;
            let c = conn.lock().unwrap();
            record_local_only(&c, &[id])?;
            queue_online(&c, &[id], "offline")?;
            drop(c);
            let mut r = res.lock().unwrap();
            r.queued += 1;
            r.offline = true;
            drop(r);
            tick(true, &format!("Offline: {} - {} waits for its online check", t.artist, t.title));
            return Ok(());
        }
        *offline_streak.lock().unwrap() = 0;
        if !online_votes {
            res.lock().unwrap().no_match += 1;
        }
        let ok = online_votes || errors.is_empty();
        {
            let c = conn.lock().unwrap();
            let mut changed = false;
            for f in VOTE_FIELDS {
                let cur = t.current[f].as_deref();
                let has = cur.map(|c| !c.trim().is_empty()).unwrap_or(false);
                let Some(o) = crate::combine::combine(f, &votes, has, true) else { continue };
                match o.kind {
                    crate::combine::Kind::Conflict => res.lock().unwrap().conflicts += 1,
                    crate::combine::Kind::Agreed | crate::combine::Kind::Single => {}
                    crate::combine::Kind::LocalOnly => {}
                }
                if crate::combine::record(&c, id, &o, cur)?.is_some() {
                    res.lock().unwrap().fields += 1;
                    changed = true;
                }
            }
            if changed {
                res.lock().unwrap().changed += 1;
            }
            c.execute("DELETE FROM online_queue WHERE track_id=?1", [id])?;
        }
        if let Some(k) = &akey {
            if online_votes {
                run.put_album(conn, k, t.current["album"].as_deref().unwrap_or(""), &votes);
            }
        }
        conn.lock().unwrap().execute(
            "INSERT INTO catalog_checked(track_id, checked_at) VALUES (?1, ?2) ON CONFLICT(track_id) DO UPDATE SET checked_at=excluded.checked_at",
            params![id, now_ms()],
        )?;
        let n = {
            let mut d = done.lock().unwrap();
            *d += 1;
            *d
        };
        tick(ok, &format!("Online analysers: {n} of {} ({} - {})", ids.len(), t.artist, t.title));
        Ok(())
    };
    let first_err: Mutex<Option<crate::Error>> = Mutex::new(None);
    std::thread::scope(|s| {
        for _ in 0..12 {
            s.spawn(|| loop {
                if crate::jobs::wait_or_cancelled(ctl) || first_err.lock().unwrap().is_some() {
                    return;
                }
                let i = {
                    let mut n = next.lock().unwrap();
                    if *n >= ids.len() {
                        return;
                    }
                    *n += 1;
                    *n - 1
                };
                if let Err(e) = one(ids[i]) {
                    first_err.lock().unwrap().get_or_insert(e);
                }
            });
        }
    });
    if let Some(e) = first_err.into_inner().unwrap() {
        return Err(e);
    }
    let mut r = res.into_inner().unwrap();
    r.album_hits = *run.hits.lock().unwrap();
    r.skipped_asks = *run.skipped.lock().unwrap();
    Ok(r)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(s: &str, f: &str, x: &str) -> Vote {
        vote(s, f, x)
    }

    #[test]
    fn majority_rules_match_2x() {
        // a tie decides nothing
        assert!(decide("genre", &[v("A", "genre", "House"), v("B", "genre", "Techno")], false).is_none());
        // one vote fills an empty field
        assert_eq!(decide("genre", &[v("A", "genre", "House")], false).unwrap().value, "House");
        // but never replaces an existing value
        assert!(decide("genre", &[v("A", "genre", "House")], true).is_none());
        // loose comparison: "Deep House" = "deep-house"
        let d = decide("genre", &[v("A", "genre", "Deep House"), v("B", "genre", "deep-house"), v("C", "genre", "Techno")], true).unwrap();
        assert_eq!(d.agree.len(), 2);
        assert_eq!(decide("year", &[v("A", "year", "2019-05-03"), v("B", "year", "2019")], true).unwrap().value, "2019");
        assert_eq!(vote_key("record_label", "Defected Records Ltd"), "defected");
    }

    #[test]
    fn bpm_and_key_compare_loosely_and_offline_errors_are_recognised() {
        assert_eq!(vote_key("bpm", "127.96"), vote_key("bpm", "128"));
        assert_ne!(vote_key("bpm", "64"), vote_key("bpm", "128"));
        assert_eq!(vote_key("key", "Am"), "8A");
        assert_eq!(vote_key("key", "8A"), vote_key("key", "A minor"));
        assert!(is_offline_error("network error: dns lookup failed"));
        assert!(is_offline_error("network error: timed out"));
        assert!(!is_offline_error("Invalid API key (HTTP 401)"));
        assert!(!is_offline_error("the service is busy (rate limited); try again in a minute"));
    }

    #[test]
    fn settled_skips_slow_analysers_only_when_safe() {
        let two = [v("A", "genre", "House"), v("B", "genre", "house")];
        assert!(settled("genre", &two, None, 3));
        assert!(!settled("genre", &[v("A", "genre", "House")], None, 2));
        assert!(settled("genre", &[], None, 0));
    }
}
