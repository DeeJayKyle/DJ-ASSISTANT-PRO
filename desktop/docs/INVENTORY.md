# Phase 1 — Inventory of the existing DJ Assistant

Written before any rebuild code, from the repository at
`claude/intelligent-ritchie-u2yu95` (the default branch) commit `710a6d1`
(release **v2.7.0**, 26 Nov 2026), plus its history. Everything here was checked
in the code, not only the README; where the two differ, the code is quoted.

## 1. What exists, by generation

| Generation | Where | Stack | State |
|---|---|---|---|
| 1.0 – 1.8.1 | Deleted in `0523b21`; last full tree at `0523b21^` | Tauri 2 + Rust (`crates/dj-core` 18.9k lines, `crates/dj-online` 2.5k) + React/TS (`src/`, 8.8k + Studio 3.8k) | Stopped at 1.8.1. Same catalogue schema as 2.x. |
| 2.0 – 2.4 | `dj_assistant_flutter/` at `8fd5b18` | Flutter/Dart, port of 1.x | Full feature set: library, analysis, suggestions, crates, discovery, Quick Prep, Organise Files, Upgrades, Gig Mode/Pack, Assistant, Studio |
| 2.5 | `ebcf3e6` | Flutter | Studio and Set Studio removed |
| **2.6 – 2.7 (current)** | `dj_assistant_flutter/` at `710a6d1` | Flutter, 29.3k lines in `lib/` | **Refocused**: Serato crates + metadata/analysis only. Discovery, Assistant, Organise Files, Upgrades, Duplicates, Gig, Quick Prep, Taggers UI, docs index removed in `9927b75`. |

The README still describes the 2.5 feature list (Assistant, Discovery, Gig Mode,
Organise Files…). **Those pages no longer exist in 2.7.** The rebuild brief asks for
them, so their reference implementation is the 1.x Rust code and the 2.4 Dart code.

## 2. Current (2.7) architecture

- **Shell:** Flutter Windows runner, `window_manager`, custom title bar. Riverpod
  state (`lib/ui/state.dart`). No bridge: widgets call Dart services directly.
- **Data folder:** `%APPDATA%\com.deejaykyle.djassistant` (same as 1.x's Tauri
  identifier). `accounts.json` + `catalogue.sqlite3` (first account) or
  `accounts/<id>/catalogue.sqlite3`. Also `serato_backups/`, write backups, logs.
- **Database:** SQLite via `sqlite3` package, WAL, `PRAGMA user_version = 9`
  (`lib/core/migrations.g.dart`), plus five tables created lazily with
  `CREATE TABLE IF NOT EXISTS`: `online_album_votes`, `file_sync_queue`,
  `serato_sync_queue`, `hidden_tracks`, `suggestion_decisions`.
  Custom SQL functions `fold()` (accent-insensitive) and `keynorm()` (any key → Camelot).
- **Background work:** Dart isolates via `JobsController` (scan, analyse, file sync).
- **Audio decode:** WAV/AIFF/FLAC in pure Dart; MP3/AAC/ALAC via Windows Media
  Foundation (FFI). **Ogg Vorbis and Opus are not analysed.**
- **Analysis:** ported from 1.x Rust (BPM + alt, beatgrid DP tracker, key with
  tuning, EBU R128, peak, clipping, silence, intro/outro, cues, waveform, Chromaprint).
- **Tags:** own pure-Dart reader (`tags.dart`, 1.4k lines) and writer
  (`tag_writer.dart`): ID3v2.3/2.4, FLAC Vorbis, MP4 ilst; preserves Serato GEOB.
- **Online:** one HTTP client; MusicBrainz, Deezer+Apple (`catalogs`), Spotify,
  YouTube Music, Discogs, update check. Majority-vote consensus (`consensus.dart`).
- **Serato:** reads `database V2`, `.crate` files, Markers2/BeatGrid/Autotags GEOB
  tags; **writes** `.crate` files (create/rename/move/delete) and fields in
  `database V2`, guarded by a "Serato is running" check (`tasklist`) and a ZIP backup.
- **Updates:** downloads, verifies the minisign signature and installs on close.
- **Installer:** NSIS per-user, upgrades 1.8.1 in place; not code-signed.
- **CI:** `flutter.yml` (format, analyze, `flutter test`, Linux + Windows integration
  test, Windows build); `release-flutter.yml` (manual; builds, signs update, publishes).

### Current pages (`lib/ui/hubs.dart`)

| Hub | Tab | What it does (verified in code) |
|---|---|---|
| Home | — | Bento overview, links to every page |
| Serato Crates | Crates | Tree of Serato crates read from `_Serato_/Subcrates`; rename, move, sort, merge, delete — **writes into Serato** when Serato is closed, ZIP backup first |
| | Templates | Nested crate templates (Genre → Decade → Energy…) written as `%%` sub-crates into Serato, harmonic sort |
| | Smart crates | Virtual manual/smart crates (rules), export into Serato |
| Metadata & Analysis | Tracks | Library table, search, filters, multi-select, track detail, edits |
| | Analyse | One button: names → Serato BPM/key → local energy (+BPM/key if Serato has none) → OneTagger → online majority vote → **write into files** |
| | Changes | Suggestions log with undo |
| | Health | Missing metadata, unreadable, missing files |
| | Sources | Library folders and scans |
| Backups & Settings | Settings | Appearance, library, Serato folder, file changes, reset |
| | Serato backups | List and restore ZIPs of Subcrates + database V2 |

### Finding: write-through is ON by default in 2.7

`lib/core/settings.dart:40` and `lib/core/safe_write.dart:100` default
`sync_to_files` to `'1'`, so 2.7's Analyse writes tags into the original music files
(and queues Serato `database V2` updates) unless the DJ switches it off. The README
says "off by default". The rebuild brief requires all file changes to be off by
default, so the rebuild deliberately **does not** carry this default over.

## 3. Data that must be preserved (migration inventory)

| Data | Where in 2.7 | Notes for migration |
|---|---|---|
| Accounts | `accounts.json` (`id`, `name`, `color`, last used) | Each account = one catalogue. Import one account at a time. |
| Library roots | `library_roots` | Paths + `path_key` (NFC, lower-case, backslashes). Status online/offline. |
| Tracks | `tracks` | Stable `id` + random `uid`. File values only. `presence`, `removed_at`, hashes. |
| User values | `track_user` | genre, year, bpm, key, energy, rating, mood, color, notes, version, clean/explicit, title, artist, album, original_year, record_label, **event**. Highest priority. |
| Custom tags | `tags`, `track_tags` | |
| Crates | `crates`, `crate_tracks` | manual/smart, `rules_json`, parent, category, include/exclude, position |
| Crate templates | setting `crate_tree_templates` (JSON) | Nested templates for the tree builder |
| Labels | setting `labels_json` | |
| Analysis | `analysis` | Estimates with method + version; waveform/fingerprint BLOBs; beatgrid JSON |
| Suggestions | `suggestions`, `suggestion_decisions` | pending/accepted/rejected; previous value + who accepted (undo) |
| Duplicate decisions | `duplicate_reviews` | |
| File-change history | `change_log`, `file_ops` | Includes backup paths. **Imported as read-only history**; backups stay where they are. |
| Sets, gigs, history | `set_plans`, `gigs`, `gig_events`, `play_history` | From 2.4 and earlier; 2.7 keeps tables but no UI |
| Discovery | `followed`, `discovery`, `pref_feedback` | Same |
| Online state | `catalog_checked`, `online_album_votes` | Cache only; safe to skip or carry |
| Queues | `file_sync_queue`, `serato_sync_queue` | Pending writes. **Not imported** (rebuild never writes without a fresh preview); reported. |
| Hidden tracks | `hidden_tracks` | Imported |
| Settings | `settings` | Known keys mapped; unknown keys reported, never guessed |
| Credentials | Windows Credential Manager (target `<service>.DJ Assistant`) | Never read by migration; the DJ re-enters keys |
| Serato backups | `<data>/serato_backups/*.zip` | Left in place, listed |
| Personal files index | `doc_roots`, `documents` | 1.x-only feature; reported, not imported |

File formats in play: MP3 (ID3v2.3/2.4 + GEOB `Serato Markers2`, `Serato BeatGrid`,
`Serato Autotags`, `Serato Overview`, `Serato Analysis`), FLAC (Vorbis comments with
base64 Serato blocks), M4A (ilst + `----:com.serato.dj` atoms), WAV, AIFF, Ogg, Opus;
Serato `database V2` and `.crate` (UTF-16BE TLV), Serato history (`master.sqlite`,
history CSV); rekordbox XML; M3U8; CSV.

## 4. Incomplete, unreliable or documentation-only

| Item | Evidence |
|---|---|
| Never hand-tested on a real Windows PC with a real library and Serato | README "Known limitations"; ROADMAP marks most Serato items "not yet on files Serato wrote" |
| Serato `database V2` writes | Implemented; tested only on files built by the tests, not on a real Serato library |
| Ogg Vorbis / Opus analysis | Not implemented in 2.x (no decoder) |
| Live online calls | Tested with recorded responses only |
| Assistant, Discovery, Organise Files, Upgrades, Duplicates UI, Gig Mode/Pack, Quick Prep | Removed in 2.6; README still lists them |
| rekordbox XML / Serato `.crate` exports | "not yet opened in rekordbox/Serato" (ROADMAP) |
| AcoustID lookup | 1.x only; tested with fakes |
| Installer | Not code-signed (SmartScreen warning) |
| Write-through default | ON in code, OFF in README (see §2) |

## 5. Assumptions

1. The DJ keeps using 2.7 while the rebuild is reviewed; the rebuild must never open
   2.7's data folder for writing. It uses its own identifier
   `com.deejaykyle.djassistant.next` and its own data folder.
2. "Existing behaviour" for removed features = the last implementation (1.x Rust
   or 2.4 Dart), since the brief explicitly asks for them.
3. Serato DJ Pro 3.x/4.x file formats as documented by the community and as already
   parsed by 1.x/2.x. No Serato installation or real Serato data is available here.
4. Windows 10/11 x64 with WebView2 (preinstalled on Windows 11, bootstrapped by the
   Tauri installer on 10).

## 6. Risks

| Risk | Mitigation |
|---|---|
| Rebuild writes into the live 2.7 catalogue | Separate identifier and data folder; migration opens the old DB read-only from a verified **copy** |
| Serato data damaged | Rebuild never writes Serato files in place; crate export only to a user-chosen folder, never overwriting |
| Music files damaged | All file changes off by default; preview → approval → identity check → verified backup → staged write → verify → journal → undo |
| Tauri WebView2 differences from Linux WebKitGTK | Windows CI builds and runs Rust tests on `windows-latest`; UI checked in Chromium; hand test still needed |
| Python worker packaging on Windows | PyInstaller one-folder build in Windows CI; app works with the worker missing |
| Analysis accuracy on real music | Values labelled as estimates with confidence; DJ values win |
| Large libraries | Indexed queries, paged virtual table, measured benchmarks (see PERFORMANCE.md) |
