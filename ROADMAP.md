# Roadmap

The current version is **3.2 (Flutter, CrateMate merge)**. 2.x sections describe the release before local DSP was removed. Sections for 1.x (v1.0–v1.5) describe the legacy Tauri app; their features carried over to 2.0 (see `dj_assistant_flutter/MIGRATION.md`).

**Tested** = implemented with automated tests (Flutter tests on Linux and Windows CI for 2.x; Rust integration tests and the browser e2e test for 1.x). **Implemented** = built and exercised, limited automated coverage. **Planned** = not built.
Every item still needs **manual testing on a real Windows PC with a real library** (see docs/TESTING.md).


## v3.2 (CrateMate merge)

| Area | Feature | Status |
|---|---|---|
| Tags | Google Search, YouTube Music and YouTube race; second, thorough Google search for what is missing | Tested (recorded and fake replies); not yet run against the live services |
| Tags | Fixed DJ genre list; source statistics; six old services and the Judge removed | Tested |
| Files | Import, Clean up, Remove duplicates, Batch rename, Genre folders, Convert; trash, history, undo | Tested (real files on Linux); needs a hand test on Windows |
| Serato | Crates and `database V2` follow moved files | Tested (built Serato files); not yet on a real `_Serato_` folder |
| UI | New look, theme follows Windows, Home tools and checklist, activity log, folder drop | Screen tests at 900×600 → 1920×1080 |

## v3.0 (Flutter, cloud architecture)

| Area | Feature | Status |
|---|---|---|
| Cleanup | Legacy 1.x/3.0-alpha Tauri app (`desktop/`), local DSP (BPM, beatgrid, key, loudness, waveform, fingerprint), desktop tagger wrappers and local-LLM clients removed | Done |
| Catalogue | `tracks.audio_sha256` (tag-independent SHA-256), `cloud_analysis_cache`, `track_embeddings`; duplicates hydrated from cache with no API call | Tested |
| Cloud | AudioSnippetService: 25 s mono 64 kbps Opus from 0:30 (0:05 under 45 s), plus MP3 for embeddings; bundled LGPL ffmpeg | Tested (real ffmpeg on Linux); Windows bundle needs a hand test |
| Cloud | OnlineMetadataService: MusicBrainz, Deezer, GetSongBPM, Last.fm with throttling and backoff; every service off until switched on | Tested (fakes, parsers, network audit) |
| Cloud | Gemini (`gemini-3.8-flash`): audio analysis, metadata Judge, `gemini-embedding-2` vectors, read-only Assistant Action Cards | Tested (mocked HTTP); not yet run against the live API |
| Crew | Scout → Librarian → Gemini Brain → Clerk, pausable, Review first / Fill empty / Apply confident | Tested |
| Discovery | Tracklist import (CSV, Spotify export, "Artist - Title"), local matching with Gemini verification; tracks that fit a crate | Tested (parser, matcher) |
| Duplicates | Vector duplicates at cosine ≥ 0.96 | Tested |
| Build | `build-windows.yml`: Flutter 3.47.9, format/analyze/test, release build with ffmpeg, zip + SHA256SUMS, release on `v*` tags | Written; first CI run pending |

## v2.4 (Flutter, prepared)

| Area | Feature | Status |
|---|---|---|
| Suggestions | Review-first by default (`fix_mode`: review / fill empty / apply confident); one-time notice | Tested |
| Suggestions | Individual and batch approve/reject; field and source filters; "by you / automatic / earlier" | Tested (service); screen checked at 8 sizes |
| Suggestions | Exact undo of accepted suggestions (previous value kept); undo all automatic changes; refuses when changed since | Tested |
| Organise Files | Own off-by-default switch (`organise_mode`); legacy `allow_file_changes` libraries keep it | Tested |
| Organise Files | Full preview with per-item ticks and a second confirmation; blocked conflicts; skip if changed since preview | Tested (service); dialog needs a hand test on Windows |
| Organise Files | Hash check before/after every move; replacement (old file kept, verified copy in, undo as a whole) | Tested (synthetic files) |
| Organise Files | Per-track Serato notes from `database V2`, crates and in-file cues/loops/beatgrid (read only) | Tested (built Serato files); not yet on a real `_Serato_` folder |
| Organise Files | Duplicates removal UI, tag edits from the catalogue with per-file ticks, Removed files list before emptying | Builds; screen checked; needs a hand test |
| Upgrades | Low-bitrate list, owned better copies, file facts, keep-as-is | Tested |
| Upgrades | Side-by-side comparison with loudness-matched players; store search links; replace via Organise | Builds; playback needs a hand test on Windows |
| Layout | Resizable assistant (drag or arrow keys, remembered), Ctrl+Shift+J, overlay below 960 px; status bar shows file-change modes | Screen tests at 900×600 → 1920×1080, long names, every assistant mode |
| Docs | README, TESTING, ROADMAP, assistant guide and release notes for 2.4 | Done |

## v2.1 (Flutter)

| Area | Feature | Status |
|---|---|---|
| Analysis | Whole-file beatgrid (DP beat tracking): tempo markers, first beat, downbeat; stored per track | Tested (synthetic audio); real music to be checked against Serato |
| Analysis | BPM range setting (auto, 58–115, 68–135, 78–155, 88–175) | Tested |
| Analysis | Tuning-aware key; key skipped below 4 kHz sample rate | Tested (synthetic) |
| Analysis | Serato's own beatgrid and BPM read from file tags (MP3, FLAC), never written | Tested (built tags); not yet on files Serato wrote |
| Export | rekordbox XML carries each beatgrid as TEMPO markers | Tested; not yet opened in rekordbox |
| Studio | Prepared stems: split once, kept in app data, size cap; Prepare stems for a crate | Tested (file format, cache); UI needs a hand test on Windows |
| Library | Auto-import: finished downloads (audio and ZIPs) copied into an Inbox folder, scanned, analysed and added to an Inbox crate; downloads never moved or deleted | Tested (service and session); needs a hand test on Windows with real store downloads |
| DJ Decks | New layout: scrolling waveforms with beatgrids, deck panels, mixer, hot cue / loop / stem pads, library strip | Builds; needs a hand test on Windows |
| Gig Mode | Next up: ranked next tracks after the last play; Cool / Hold / Lift energy direction; tempo window with half/double time; Camelot key gate (strict, semitone lift, off); loosen hints | Tested (unit + screen) |
| Serato | Hot cues and saved loops read from Serato Markers2 (MP3, FLAC), shown in track details, never written | Tested (built tags); not yet on files Serato wrote |
| Export | rekordbox XML carries Serato hot cues (pads A–H) and saved loops (memory loops) | Tested; not yet opened in rekordbox |
| Serato | History CSV matching falls back to file path/name and likely title + artist matches | Tested |
| Gig Mode | Follow Serato: plays from Serato DJ 4's history marked as played every 15 s (read from a copy) | Tested (built database); needs a hand test with Serato running |
| Set Studio | Mix grades and per-slot issues; key mode, half/double time, tempo ramp, artist gap, energy band, opening track | Tested |
| Import | rekordbox XML playlists → crates of matching tracks | Tested (built XML); not yet on a real rekordbox export |
| Import | Serato DJ 4 play history from `master.sqlite` (copy), once per session | Tested (built database); not yet on a real Serato database |
| Discovery | Playlist files (M3U, M3U8, CSV) matched; shopping list CSV with store links | Tested |
| Library Map | Tempo × energy chart coloured by Camelot key, search, click to open | Tested (unit + screen) |

See docs/SERATO_STUDY.md and docs/DAJENT_STUDY.md for what was learned from other apps' designs and how each feature was built independently.

## v1.5

| Area | Feature | Status |
|---|---|---|
| Studio | Four-stem separation (DSP: STFT, harmonic/percussive medians, centre and band masks), parallel workers, stems sum back to the mix | Tested (unit + e2e) |
| Studio | Key, tempo, beat phase, live chords; MIDI for bass, melody, vocal melody, chords and drums | Tested (synthetic audio) |
| Studio | Remix: clips from tracks or stems, move/trim/loop, tempo and key sync (WSOLA + pitch shift), mix and track export | Tested |
| Studio | DJ Decks: realtime tempo/key (AudioWorklet), Sync, Match key, stem toggles, crossfader | Tested (e2e); real-music feel needs a hand test on Windows |
| Studio | Synth Lab and Drum Lab: sounds and kits from words, keyboard/MIDI play, WAV + SFZ downloads | Tested |
| Studio | Saves only new WAV/MIDI/SFZ/JSON files; folder saves only inside folders the Studio just created | Tested |
| Studio | AI-quality stem separation | Planned (needs a permissively licensed offline model) |

## v1.4

| Area | Feature | Status |
|---|---|---|
| Auto-prep | Analysis + suggestions + recommended fixes after every scan (catalogue only), run on demand | Tested |
| Organise Files | Tags from catalogue, rename by template, sort into folders, folder rename, restorable removal, duplicate replace, undo | Tested (integration + e2e rename/undo) |
| Export | Serato .crate (round-trip with our importer), rekordbox XML, folders | Tested; not yet opened in real Serato/rekordbox |
| Look & sound | Colour presets, custom accent, backgrounds, transitions, speed, sounds | Tested (e2e theme); sounds checked in code only |
| Windows | Splash, close animation, taskbar icon, tray icon, dark first frame, optimised build | Builds; needs a check on a real Windows PC |

## v1.3

| Area | Feature | Status |
|---|---|---|
| Quick Prep | Add a folder → read-only scan → analysis → four paths (clean names, playlist, folders, genres) | Tested (e2e) |
| Quick Prep | Name cleanup rules, name format, inline edits, genre families, set ordering, plain-word sort requests | Tested (unit + e2e) |
| Quick Prep | Export as verified folder copy, ZIP, or playlists only; layouts with sub-folders and a playlist per folder | Tested (Rust integration + e2e) |
| Quick Prep | Clean tags written into new copies only (MP3, FLAC, M4A), audio data verified unchanged | Tested (MP3, FLAC) |
| Quick Prep | Track previews (read-only `track:` protocol with range requests, catalogued tracks only) and waveform | Tested (bridge); desktop protocol needs a manual check on Windows |
| Quick Prep | AI help for names, genres and set orders, using the assistant's model (Claude or local) | Tested with a fake model and the scripted demo model |
| Accounts | Several local accounts, no sign-in; separate catalogues; rename/remove; existing catalogue migrates | Tested (Rust + e2e) |

## v1.2

| Area | Feature | Status |
|---|---|---|
| AI assistant | Built-in app knowledge (docs/ASSISTANT_GUIDE.md as the system prompt, cached) | Tested |
| AI assistant | 31 tools over the app's commands: read (auto), screen (auto), actions (approval cards) | Tested (scripted model) |
| AI assistant | Claude provider (Messages API, raw HTTPS, refusal fallback, prompt caching) | Implemented; request shape unit-tested, no live call possible here |
| AI assistant | Local provider (Ollama, loopback only) | Tested against a fake server; not against a real Ollama |
| AI assistant | No file paths in tool results; no file-changing tools | Tested |
| Chat | /commands for app tasks, with or without AI | Tested (e2e) |

## v1.1

| Area | Feature | Status |
|---|---|---|
| Keys | Camelot / musical display setting; either notation in search, rules and Assistant (incl. Open Key) | Tested |
| Library health | Fix list for missing title/artist, genre, year, album, BPM, key: hints with evidence, bulk set, catalogue-only save | Tested |
| Video | MP4/M4V/MOV/MKV/WebM/AVI header parsing (resolution, codec, fps, duration, tags); media/resolution filters; never written | Tested |
| Video | Audio analysis of MP4/MOV/MKV/WebM where the codec is supported | Tested (AAC, Vorbis) |
| UI | Premium UI switch (Midnight Pro look from RxPOS) | Tested (e2e) |

## v1.0

| Area | Feature | Status |
|---|---|---|
| Library | Folder/drive selection, read-only scan, pause/resume/cancel, offline drives, missing files, Unicode/symlinks | Tested |
| Library | Search, quick filters (genre/decade/format/quality), rule builder, sorting, virtualised table | Tested |
| Library | Folder watcher with organisation suggestions (never moves files) | Tested |
| Catalogue | Energy, rating, colour, mood, tags, notes, overrides (title, artist, album, genre, year, original year, BPM, key, label, version, clean/explicit) | Tested |
| Crates | Manual + smart crates, nesting, manual additions/exclusions, preview | Tested |
| Crates | Cheat-sheet templates (genres, energy, utility, events, ratings, decades, genre-by-energy), labels, colour-by-energy, hygiene | Tested |
| Export | M3U8 and CSV export of crates, sets and selections | Tested |
| Analysis | BPM (+alt), key/Camelot, energy (library-relative), LUFS, peak, clipping, silence, intro/outro, cues, waveform, tempo drift, fingerprint | Tested (synthetic audio; accuracy on real music to be validated) |
| Suggestions | Local heuristics, analysis, accept/edit/reject, bulk accept | Tested |
| Suggestions | MusicBrainz (original year, album, label, genre), AcoustID fingerprint lookup | Tested with fakes; live calls not yet verified |
| Duplicates | Exact (full hash) vs possible vs alternate, review notes | Tested |
| Quality | Configurable low-bitrate rule (lossless/unknown never flagged) | Tested |
| Health | Missing metadata, unreadable, unsupported, offline, missing, last-scan problems | Tested |
| Discovery | Crate fit, gaps, overplayed alternatives, version-aware tracklist matching, learning inspect/disable/reset, store links | Tested |
| Discovery | Last.fm similar artists/tracks, MusicBrainz new releases for followed artists | Tested with fakes; live calls not yet verified |
| Set Studio | Planner with energy curves, transition notes, alternatives, emergency tracks, save/export/crate | Tested |
| Gig | Gig mode (requests, notes, play log, background pause), recap + export | Tested |
| Gig | Gig pack: preview, free-space check, verified copy, manifest, playlist, missing report | Tested |
| Serato | Read-only crate import, history CSV import | Tested (synthetic crate files; real Serato files to be validated) |
| Safety | Opt-in tag writing with preview, change check, verified backup, audio + Serato GEOB preservation, atomic replace, rollback | Tested (MP3 GEOB case); FLAC/M4A writing implemented, lighter coverage |
| Personal files | Opt-in index, text search (txt/md/csv/json/docx/odt…), duplicates, encrypted/unreadable flags, organisation ideas | Tested |
| Assistant | Rule-based search/filter/navigation incl. set planning requests | Tested |
| App | Glass UI per mock-up, RxPos motion, light/dark, glass/solid, reduced motion, custom title bar | Implemented (visual e2e screenshots) |
| App | Signed auto-update via GitHub releases | Implemented; needs public release hosting + signing secret (docs/UPDATES.md) |
| Privacy | No network in core (dependency audit + syscall trace), Credential Manager for keys | Tested (Linux); Credential Manager on Windows not yet hand-tested |

## Later

| Feature | Status |
|---|---|
| Accuracy validation of analysis on Herbie's real library; tuning | Planned |
| Waveform zoom and beatgrid view; Serato cue comparison (read-only) | Planned |
| Charts / radio-show / festival tracklist sources (permitted APIs only) | Planned |
| Request queue from phones on the same network | Planned |
| Local stem separation (only if a permissively licensed, offline model is practical) | Planned |
| Code-signed installer | Planned (needs a certificate) |
| Physical folder organisation (moves/renames) | Shipped in Organise Files mode (opt-in, previewed, undoable, with Serato warnings) |
| Carry Serato cues and beatgrid into a replacement file | Planned, opt-in only: timing can shift between encodes, so it needs offset checks and a hand test with Serato |
| Spectral (frequency-cutoff) estimate in Upgrades' comparison | Planned; MP3/AAC decoding is Windows-only, so it needs testing there. Always shown as a clue, not proof |
