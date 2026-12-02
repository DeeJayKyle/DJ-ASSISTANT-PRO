# Feature parity matrix

Reference points: **2.7** = current Flutter app (`dj_assistant_flutter/`, v2.7.0);
**2.4** = last Flutter version with the full feature set; **1.x** = Tauri/Rust app
(last tree at `0523b21^`). Rebuild = this directory (`desktop/`).

Verification status:
- **Verified (Linux)**: automated tests pass in this Linux sandbox.
- **Verified (Win CI)**: tests pass on GitHub Actions `windows-latest`.
- **Built**: implemented and exercised by hand in the browser preview, limited automated coverage.
- **Partial**: some of the behaviour is there; the gap is stated.
- **Gap**: not in the rebuild. The Flutter app stays the tool for it.

Status column is updated after each phase. See `CHECKLIST.md` for the phase log
and `TESTING.md` for the exact test runs behind each status.

| # | Area | Existing behaviour (source) | Rebuild approach | Migration needs | Status |
|---|---|---|---|---|---|
| 1 | Library roots | Add folders/drives, offline status kept (2.7, 1.x) | Rust `scanner` + `library_roots`; removable drives by path; offline never deletes | `library_roots` copied, path keys kept | see CHECKLIST |
| 2 | Scanning | Read-only background scan, pause/resume/cancel, incremental by size+mtime, batched writes (2.7, 1.x) | Rust scanner (1.x lineage): bounded reader pool, single writer, `catch_unwind` per file, no link following outside scope | `scans` history copied | |
| 3 | Formats | MP3, FLAC, WAV, AIFF, M4A, Ogg, Opus, video headers (2.7) | `lofty` tags/properties, video header parser | — | |
| 4 | Search & filters | Accent-insensitive search; genre/decade/format/quality filters; rule builder (2.7) | SQL with `fold()`; whitelisted rule→SQL; paged queries; facets | — | |
| 5 | Catalogue edits | `track_user` values win over file values; file values visible (2.7) | Same three layers: file / user / suggestion | `track_user` copied incl. `event` | |
| 6 | Custom tags, colours, ratings, notes | (2.7) | Same tables | `tags`, `track_tags` | |
| 7 | Offline drives | Root offline → tracks kept, presence unchanged (2.7, 1.x) | Same; missing ≠ deleted | — | |
| 8 | Track detail & artwork | Detail panel; artwork (2.7 reads picture) | Detail drawer; embedded artwork served through a read-only protocol | — | |
| 9 | Manual & smart crates | Nested, rules AND/OR, ranges, exclusions, manual add/remove (2.7, 1.x) | Rust `crates` + `rules` | `crates`, `crate_tracks`, `rules_json` | |
| 10 | Crate templates | Cheat-sheet templates (1.x) + nested tree templates Genre→Decade→Energy (2.7) | Editable templates stored as JSON; tree builder creates **catalogue** crates | setting `crate_tree_templates` | |
| 11 | Crate hygiene / duplicates in crates | (1.x, 2.4) | `templates::hygiene` | — | |
| 12 | Exports | M3U8, CSV, Serato `.crate` (new file), rekordbox XML (1.x, 2.4) | Same, to a user-chosen folder, never overwrite | — | |
| 13 | Serato crate management **in place** | Rename/move/merge/delete in `_Serato_/Subcrates`, guarded + ZIP backup (2.7) | **Not in rebuild by design** (brief §10: no Serato modification by default). Read-only view + export to chosen folder | — | Gap (intentional) — keep 2.7 for in-place edits |
| 14 | Serato `database V2` sync | Writes genre/year/album/label/grouping into DB V2 (2.7) | **Not in rebuild by design**; read-only import of DB V2 | `serato_sync_queue` reported, not imported | Gap (intentional) |
| 15 | Serato read | DB V2, crates, Markers2 cues/loops, BeatGrid, Autotags BPM/key, DJ 4 history `master.sqlite`, history CSV (2.7, 2.4) | Rust readers (port of 2.7 Dart + 1.x) | — | |
| 16 | rekordbox import | rekordbox XML playlists → crates (2.4) | Rust XML reader | — | |
| 17 | Local analysis | BPM+alt, beatgrid, key/Camelot, energy, LUFS, peak, clipping, silence, intro/outro, cues, waveform, Chromaprint (2.7, 1.x) | Rust (1.x `analysis.rs`, Symphonia decode) in a bounded job queue | `analysis` copied (method/version kept) | |
| 18 | Ogg/Opus analysis | Not in 2.x | Symphonia decodes Vorbis; Opus via FFmpeg in the Python worker when available | — | |
| 19 | Spectral quality clue | Planned in ROADMAP, not built | Python worker (NumPy) frequency-cutoff estimate, labelled "clue" | — | |
| 20 | Suggestions | Review-first, approve/reject, batch, exact undo, sources/evidence/confidence (2.7) | Rust `suggest` + undo of previous value | `suggestions`, `suggestion_decisions` | |
| 21 | Online lookups | MusicBrainz, Deezer/Apple, Spotify, YouTube Music, Discogs, majority vote (2.7) | `dj-online`: MusicBrainz, Deezer, Apple (iTunes Search), AcoustID, Last.fm; all off until enabled | `svc_*` settings mapped, keys re-entered | |
| 22 | Spotify / YouTube Music / Discogs lookups | (2.7) | Not ported in this pass | — | Gap — documented |
| 23 | OneTagger/beets/Picard/Mp3tag taggers | Copies-only external tools (2.4, partly 2.7) | Not ported | — | Gap — documented |
| 24 | Exact duplicates | Full-file BLAKE3 (1.x, 2.4) | Rust `duplicates` | `duplicate_reviews` | |
| 25 | Possible duplicates / alternate versions | Reasons, fingerprint confirmation (2.4) | Rust, reasons listed, never assumed same | — | |
| 26 | Low-bitrate / Upgrades | Threshold default 128, lossless/unknown never flagged, better copies, store links (2.4) | Rust `health` + Upgrades view | `low_bitrate_kbps` | |
| 27 | Side-by-side listening | Loudness-matched players (2.4) | Two `<audio>` players via read-only media protocol, gain from LUFS, labelled | — | |
| 28 | Tag writing | Opt-in; preview, unchanged check, verified backup, preserve Serato GEOB, rollback (1.x, 2.7) | Rust `safe_write` (1.x) + operation journal | `change_log` imported as history | |
| 29 | Rename/move/organise/replace/remove | Organise Files, holding area, undo (1.x, 2.4) | Rust `organize` + journal | `file_ops` imported as history | |
| 30 | Write-through on accept | Default ON in 2.7 | Off by default; every write goes through preview | `sync_to_files` **not** carried as on | Intentional change |
| 31 | Health | Missing metadata, unreadable, unsupported, offline, missing (2.7) | Rust `health` | — | |
| 32 | Set preparation | Set Studio planner, energy curve, transitions (1.x, 2.4) | Rust `sets` with visible reasons, every slot overridable | `set_plans` | |
| 33 | Gig Mode / Gig Pack | (1.x, 2.4) | Gig pack (verified copies) kept in core; Gig Mode UI not ported | `gigs`, `gig_events` | Partial |
| 34 | Quick Prep | (1.x, 2.4) | Not ported as its own page; covered by crates + export | — | Gap — documented |
| 35 | Discovery | Crate fit, gaps, overplayed, tracklist matching, Last.fm, MusicBrainz releases (1.x, 2.4) | Rust `discovery` | `followed`, `discovery`, `pref_feedback` | |
| 36 | Assistant | Sidebar, rule-based offline helper, opt-in AI (Claude, OpenAI-compatible, Ollama), action cards (1.x, 2.4) | Rust `assistant` + `agent`; sidebar open by default, resizable/hide/full width | AI settings mapped; keys re-entered | |
| 37 | Accounts | Local accounts (1.x, 2.7) | Rust `accounts` (own data folder) | `accounts.json` read from copy | |
| 38 | Folder watcher | (1.x, 2.4) | Rust `watcher` | — | |
| 39 | Inbox auto-import | (2.1–2.4) | Not ported | `inbox_imports` reported | Gap |
| 40 | Studio (stems, decks, synth) | Removed in 2.5 | Not ported (removed by the DJ) | — | Out of scope |
| 41 | Personal files index | 1.x | Not ported | `documents` reported | Out of scope |
| 42 | Themes & layout | Dark/light, accents, reduced motion (2.7) | Dark/light, custom accent, panel sizes saved, reduced motion | `theme`, `accent`, `motion` | |
| 43 | Keyboard | Ctrl+0..3, Ctrl+K, F1 (2.7) | Ctrl+K palette, Ctrl+F, Ctrl+J, F1, context menus | — | |
| 44 | Updates | Signed auto-update via GitHub (2.7) | **Disabled**: must not compete with 2.7's update channel. Documented in RELEASE.md | — | Intentional gap |
| 45 | Installer | NSIS per-user, upgrades 1.8 (2.7) | Tauri NSIS bundle, separate product name, worker included, unsigned | — | |
| 46 | Migration from 2.7 | — | Read-only inventory → dry-run → verified backup copy → import into new DB → verify → rollback | all of the above | |
| 47 | Python worker | — | Versioned JSON-lines protocol, Rust supervisor, timeouts/cancel/restart | — | |
| 48 | Privacy | All online off by default, network audit test (2.7) | Same; Rust-only networking; audit test | — | |
