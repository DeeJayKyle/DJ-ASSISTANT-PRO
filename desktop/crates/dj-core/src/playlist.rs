//! Playlist to crate: match a pasted list, a CSV export (Spotify via
//! Exportify, Serato, rekordbox, spreadsheets), an M3U/M3U8 playlist or a
//! Spotify playlist against the music you already own, then create a crate
//! from the matches and list what's missing.
//!
//! Matching reuses the tracklist matcher: versions are never treated as the
//! same track, and uncertain matches are shown as "possibly owned" for the DJ
//! to tick. Creating the crate changes the catalogue only.
use crate::crates::{self, CrateInput};
use crate::discovery;
use crate::error::{invalid, Result};
use crate::paths;
use crate::serato::split_csv_line;
use crate::text::fold;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

/// What kind of list the text looks like.
pub fn detect(text: &str) -> &'static str {
    let first = text.lines().find(|l| !l.trim().is_empty()).unwrap_or("");
    if first
        .trim_start_matches('\u{feff}')
        .trim()
        .eq_ignore_ascii_case("#EXTM3U")
        || text.lines().any(|l| l.starts_with("#EXTINF"))
    {
        "m3u"
    } else if header_columns(first).is_some() {
        "csv"
    } else {
        "text"
    }
}

/// (artist column, title column) when the line is a CSV header we understand.
fn header_columns(line: &str) -> Option<(usize, usize)> {
    if !line.contains(',') {
        return None;
    }
    let cols: Vec<String> = split_csv_line(line.trim_start_matches('\u{feff}'))
        .iter()
        .map(|c| fold(c))
        .collect();
    let find = |names: &[&str]| cols.iter().position(|c| names.contains(&c.as_str()));
    let artist = find(&[
        "artist name(s)",
        "artist names",
        "artist name",
        "artist",
        "artists",
        "track artist",
    ])?;
    let title = find(&[
        "track name",
        "title",
        "name",
        "song",
        "song name",
        "track",
        "track title",
    ])?;
    Some((artist, title))
}

/// Normalise any supported input into "Artist - Title" lines, plus the track
/// ids already matched exactly by file path (M3U entries in the library).
pub fn to_lines(
    conn: &Connection,
    text: &str,
) -> Result<(String, Vec<String>, Vec<(String, i64)>)> {
    if text.len() > 2_000_000 {
        return invalid("that list is too long");
    }
    let kind = detect(text);
    let mut lines = vec![];
    let mut by_path = vec![];
    match kind {
        "csv" => {
            let mut it = text.lines();
            let (ai, ti) = header_columns(it.next().unwrap_or("")).unwrap_or((0, 1));
            for l in it {
                if l.trim().is_empty() {
                    continue;
                }
                let c = split_csv_line(l);
                let artist = c.get(ai).cloned().unwrap_or_default();
                // Exportify separates several artists with ';' or ','.
                let artist = artist.split(';').next().unwrap_or("").trim().to_string();
                let title = c.get(ti).cloned().unwrap_or_default();
                if title.is_empty() {
                    continue;
                }
                lines.push(format!("{artist} - {title}"));
            }
        }
        "m3u" => {
            let mut pending: Option<String> = None;
            for l in text.lines() {
                let l = l.trim().trim_start_matches('\u{feff}');
                if l.is_empty() || l.eq_ignore_ascii_case("#EXTM3U") {
                    continue;
                }
                if let Some(info) = l.strip_prefix("#EXTINF:") {
                    pending = info.split_once(',').map(|(_, n)| n.trim().to_string());
                    continue;
                }
                if l.starts_with('#') {
                    continue;
                }
                // A file entry: try the library by path first.
                let key = paths::path_key_with(l, paths::CASE_INSENSITIVE);
                let id: Option<i64> = conn
                    .query_row(
                        "SELECT id FROM tracks WHERE path_key=?1 AND presence='present'",
                        params![key],
                        |r| r.get(0),
                    )
                    .optional()?;
                let label = pending.take().unwrap_or_else(|| {
                    std::path::Path::new(&l.replace('\\', "/"))
                        .file_stem()
                        .map(|s| s.to_string_lossy().to_string())
                        .unwrap_or_else(|| l.to_string())
                });
                match id {
                    Some(id) => by_path.push((label, id)),
                    None => lines.push(label),
                }
            }
        }
        _ => {
            lines = text.lines().map(|l| l.to_string()).collect();
        }
    }
    Ok((kind.to_string(), lines, by_path))
}

/// Match a list against the library.
pub fn match_list(conn: &Connection, text: &str) -> Result<Value> {
    let (kind, lines, by_path) = to_lines(conn, text)?;
    let mut res = discovery::match_tracklist(conn, &lines.join("\n"))?;
    if !by_path.is_empty() {
        let arr = res["lines"].as_array_mut().expect("lines");
        for (label, id) in &by_path {
            arr.push(json!({"text": label, "status": "owned", "track_id": id, "match": label, "note": "Same file as in the playlist"}));
        }
        res["owned"] = json!(res["owned"].as_i64().unwrap_or(0) + by_path.len() as i64);
    }
    res["format"] = json!(kind);
    Ok(res)
}

/// Create a normal crate holding the chosen tracks, in the given order.
pub fn create_crate(
    conn: &Connection,
    name: &str,
    ids: &[i64],
    parent_id: Option<i64>,
) -> Result<Value> {
    if ids.is_empty() {
        return invalid("tick at least one matched track for the crate");
    }
    let c = crates::create(
        conn,
        &CrateInput {
            name: name.to_string(),
            kind: "manual".into(),
            color: None,
            category: Some("Playlist".into()),
            parent_id,
            rules: None,
        },
    )?;
    let mut seen = std::collections::HashSet::new();
    let ordered: Vec<i64> = ids.iter().copied().filter(|i| seen.insert(*i)).collect();
    let added = crates::add_tracks(conn, c.id, &ordered)?;
    Ok(json!({"crate_id": c.id, "name": c.name, "added": added,
        "note": "A crate was created in DJ Assistant. No music files were changed."}))
}

/// The playlist id from a Spotify link or URI.
pub fn spotify_id(link: &str) -> Option<String> {
    let l = link.trim();
    let id = if let Some(rest) = l.strip_prefix("spotify:playlist:") {
        rest
    } else {
        let i = l.find("/playlist/")?;
        &l[i + "/playlist/".len()..]
    };
    let id: String = id
        .chars()
        .take_while(|c| c.is_ascii_alphanumeric())
        .collect();
    if id.is_empty() {
        None
    } else {
        Some(id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_formats_and_spotify_links() {
        assert_eq!(detect("#EXTM3U\n#EXTINF:200,A - B\nC:\\a.mp3"), "m3u");
        assert_eq!(
            detect("\"Track Name\",\"Artist Name(s)\",\"Album\"\nX,Y,Z"),
            "csv"
        );
        assert_eq!(detect("Artist - Title"), "text");
        assert_eq!(
            spotify_id("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc")
                .as_deref(),
            Some("37i9dQZF1DXcBWIGoYBM5M")
        );
        assert_eq!(
            spotify_id("spotify:playlist:abc123").as_deref(),
            Some("abc123")
        );
        assert_eq!(spotify_id("https://example.com"), None);
    }

    #[test]
    fn csv_columns_are_found_by_name() {
        assert_eq!(
            header_columns("Track URI,Track Name,Artist Name(s),Album Name"),
            Some((2, 1))
        );
        assert_eq!(header_columns("title,artist"), Some((1, 0)));
        assert_eq!(header_columns("foo,bar"), None);
    }
}
