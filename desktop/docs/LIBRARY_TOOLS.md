# Library tools (3.0)

Built from the DJ's v3 feature list. This first set changes the **DJ Assistant
catalogue only**: music files and Serato's `_Serato_` folder are read, never written.
Tools that move or copy files (backup and restore, library migration, new music
intake) and tools that need real-hardware testing (cue points, USB/rekordbox prep)
come in later pull requests.

| Tool | Page | What it does | Safety | Status |
|---|---|---|---|---|
| Missing tracks | Library → Missing tracks | Matches each missing entry to its likely new location using identical contents, audio fingerprint, file size, file name, artist/title and length; shows old and new paths with the evidence and a confidence | Nothing relinks until the DJ ticks it and approves; the old entry keeps its id, crates, edits, tags, history and analysis; each relink can be undone; files and Serato untouched | Verified (Linux): `tests/tools.rs`, e2e |
| Duplicate finder | Analyse → Duplicates | New **Same audio** group (Chromaprint fingerprints match although names/tags differ) and a **Which to keep?** panel: quality, sample rate, crates, Serato cue points and loops (read from the file), plays, edits, audio match, and a suggested keeper with reasons | Read only; replacing copies goes through the existing File changes preview (merges crates/edits into the kept copy, holding area, undo) | Verified (Linux) with generated audio; not yet on real re-encodes |
| Versions | Analyse → Versions | Groups each song's Original, Clean/Explicit, Remix (with remixer), Extended, Radio edit, Instrumental, Acapella, DJ intro and Live versions apart from true duplicates; flags versions with several copies; side-by-side listening (loudness-matched) | Read only | Verified (Linux) |
| Crate manager | Library → Crate manager | Full crate tree with empty crates, crates with missing tracks and lookalike names flagged; remove empty crates; merge crates. Serato tab reads `Subcrates` and `neworder.pref`: empty crates, crates with missing files, crates possibly hidden | Crate lists only. Crates holding only missing tracks are never removed. Serato tab is read only | Verified (Linux) with built crate files; not yet on a real `_Serato_` folder |
| Playlist to crate | Prepare → Playlist to crate | Matches a Spotify playlist link, a pasted list, a CSV (Exportify, spreadsheets) or an M3U/M3U8 against owned music; versions are never treated as the same track; tick matches → crate; missing list with store links and copy | Catalogue only. Spotify needs the Spotify service switched on and app keys; only the playlist id is sent | Verified (Linux) for text/CSV/M3U; Spotify fetch not tested live |
| Riddims | Prepare → Riddims | Groups dancehall/reggae tracks by riddim from titles, albums, comments and confirmations; possible matches by tempo plus partial audio similarity; confirm/reject; make a crate | Confirming adds a `Riddim: Name` catalogue tag; files untouched | Verified (Linux) for named riddims; audio-based suggestions need tuning on real riddim albums |

## How the audio comparison works

Local analysis already stores a Chromaprint fingerprint of each file's first two
minutes. `fpmatch.rs` compares two prints at every alignment within about six
seconds and reports the share of matching bits: re-encodes of the same recording
score about 0.9 or higher, unrelated audio about 0.5. Same-audio duplicate groups use
an index of exact 32-bit values so a large library isn't compared pair by pair.
Fingerprints only exist for analysed tracks.

## Schema

Migration 11 adds `relinks` (approved relinks with the old row, for undo) and
`riddim_reviews` (confirm/reject decisions). Nothing existing is altered.
