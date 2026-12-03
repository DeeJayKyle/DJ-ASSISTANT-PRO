# Library tools (3.0)

Built from the DJ's v3 feature list. The first set changes the **DJ Assistant
catalogue only**: music files and Serato's `_Serato_` folder are read, never written.
The second set copies or restores files, always previewed, approved and backed up.

| Tool | Page | What it does | Safety | Status |
|---|---|---|---|---|
| Missing tracks | Library → Missing tracks | Matches each missing entry to its likely new location using identical contents, audio fingerprint, file size, file name, artist/title and length; shows old and new paths with the evidence and a confidence | Nothing relinks until the DJ ticks it and approves; the old entry keeps its id, crates, edits, tags, history and analysis; each relink can be undone; files and Serato untouched | Verified (Linux): `tests/tools.rs`, e2e |
| Duplicate finder | Analyse → Duplicates | New **Same audio** group (Chromaprint fingerprints match although names/tags differ) and a **Which to keep?** panel: quality, sample rate, crates, Serato cue points and loops (read from the file), plays, edits, audio match, and a suggested keeper with reasons | Read only; replacing copies goes through the existing File changes preview (merges crates/edits into the kept copy, holding area, undo) | Verified (Linux) with generated audio; not yet on real re-encodes |
| Versions | Analyse → Versions | Groups each song's Original, Clean/Explicit, Remix (with remixer), Extended, Radio edit, Instrumental, Acapella, DJ intro and Live versions apart from true duplicates; flags versions with several copies; side-by-side listening (loudness-matched) | Read only | Verified (Linux) |
| Crate manager | Library → Crate manager | Full crate tree with empty crates, crates with missing tracks and lookalike names flagged; remove empty crates; merge crates. Serato tab reads `Subcrates` and `neworder.pref`: empty crates, crates with missing files, crates possibly hidden | Crate lists only. Crates holding only missing tracks are never removed. Serato tab is read only | Verified (Linux) with built crate files; not yet on a real `_Serato_` folder |
| Playlist to crate | Prepare → Playlist to crate | Matches a Spotify playlist link, a pasted list, a CSV (Exportify, spreadsheets) or an M3U/M3U8 against owned music; versions are never treated as the same track; tick matches → crate; missing list with store links and copy | Catalogue only. Spotify needs the Spotify service switched on and app keys; only the playlist id is sent | Verified (Linux) for text/CSV/M3U; Spotify fetch not tested live |
| Riddims | Prepare → Riddims | Groups dancehall/reggae tracks by riddim from titles, albums, comments and confirmations; possible matches by tempo plus partial audio similarity; confirm/reject; make a crate | Confirming adds a `Riddim: Name` catalogue tag; files untouched | Verified (Linux) for named riddims; audio-based suggestions need tuning on real riddim albums |

## Tools that copy or restore files

| Tool | Page | What it does | Safety | Status |
|---|---|---|---|---|
| Backup | Safety → Backup & move | Verified copies of the catalogue (SQLite `VACUUM INTO`), chosen `_Serato_` folders and chosen music folders, into a new dated folder with `manifest.json` (size + BLAKE3 of every file) | Sources only read; copies written to temp names, read back and hash-checked before being named; free space checked first | Verified (Linux) |
| Verify / test restore | same | Verify re-hashes every copy. Test restore restores catalogue and Serato parts into a scratch folder, runs SQLite `integrity_check`, parses `database V2` and crate files, hash-checks music, then deletes the scratch | Writes only to the app's own scratch folder | Verified (Linux) with built Serato files |
| Restore | same | Preview lists every file that differs or is missing; restore needs approval plus typing RESTORE | Backup re-verified first (damaged → nothing touched); every file about to be replaced, and the current catalogue, copied to a pre-restore safety folder first; files not in the backup left alone; music restore needs "Allow file changes"; scans and jobs must be idle | Verified (Linux); not yet on a real Serato folder |
| Library migration | Safety → Backup & move → Move library | Copies a music folder to a new, empty folder/drive with verification, then a separate approved switch repoints the catalogue (ids, crates, edits, analysis kept); switch back while the old folder exists | Never overwrites, never deletes originals; switch refuses if any track's copy is missing or a different size | Verified (Linux). Serato paths for the new drive (via the Serato export) **untested on real Serato** |
| New music intake | Library → New music | Reviews audio in a folder (e.g. Downloads), flags files already owned (identical contents), copies ticked files into a library folder by pattern (`{genre}`, `{artist}`, `{album}`, `{year}`, `{label}`), scans them in and adds them to a crate | Sources only read; never overwrites; needs "Allow file changes"; preview and approval | Verified (Linux) |

## Tags, cues and USB (built conservatively)

| Tool | Page | What it does | Safety | Status |
|---|---|---|---|---|
| Tag editor | Library → Tag editor | Grid of a crate's (or the selected) tracks with 17 fields; set all/ticked, fill down, find and replace, Title Case; review every change before saving | Catalogue only. A bad value saves nothing. Every batch keeps the old values; undo puts them back exactly and keeps any value changed again since. Writing to the files is the existing previewed "write tags" step, which needs "Allow file changes" | Verified (Linux): `tests/tag_tools.rs`, e2e |
| Cue overview | Tag editor → Cue points | Serato cue points (slot, time, colour, name), loops and beatgrid/BPM lock read from each file's tags, per crate | **Read only.** No cue editing or copying until tested on real Serato installs and players | Parser verified with built tags; **untested on real Serato files** |
| USB & rekordbox | Prepare → USB & rekordbox | Chosen crates become folders on a drive (nested crates nest), one `.m3u8` per crate, verified copies, optional clean tags in the copies, optional `rekordbox.xml` whose locations point at the copies | Library and Serato only read; new folder only, never overwrites; free space checked | Copying verified (Linux). **Untested on CDJs/XDJs, controllers and real rekordbox imports.** CDJs need rekordbox's own Export after importing the XML |

## How the audio comparison works

Local analysis already stores a Chromaprint fingerprint of each file's first two
minutes. `fpmatch.rs` compares two prints at every alignment within about six
seconds and reports the share of matching bits: re-encodes of the same recording
score about 0.9 or higher, unrelated audio about 0.5. Same-audio duplicate groups use
an index of exact 32-bit values so a large library isn't compared pair by pair.
Fingerprints only exist for analysed tracks.

## Schema

Migration 11 adds `relinks` (approved relinks with the old row, for undo),
`riddim_reviews` (confirm/reject decisions), `backups`, `library_moves`,
and `tag_batches`/`tag_batch_edits` (batch tag edits with old values, for undo).
Nothing existing is altered.
