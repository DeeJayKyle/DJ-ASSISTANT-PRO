# Architecture (3.x, cloud analysis)

DJ Assistant 3.x is one Flutter + pure Dart Windows app (`dj_assistant_flutter/`). There is no Rust, no C++ audio DSP and no Tauri/React code: tags come from Google Search and YouTube, audio understanding from Google Gemini, and everything that keeps a DJ's library safe stays local.

```
 music files ──► scanner ──► catalogue.sqlite3 ◄── tag race ◄──► Google Search (via Gemini) · YouTube Music · YouTube
      ▲                          │    ▲                            artist + title (file name on the second search)
      │                          │    └── Gemini Brain ◄──► gemini-3.8-flash · gemini-embedding-2
      │                          │                            25 s snippet cut by ffmpeg.exe, names, tags
      ├── safe tag writer ◄── Changes + Undo
      └── file tools (FileOps: copy · move · trash, undo) ──► Serato crates + database V2 (relink, backup first)
```

## Layout

| Folder | What's in it |
|---|---|
| `lib/core/` | Catalogue and migrations, scanner, tags, crates and rules, Suggestions, Safe Tag Writer, file write-through, **file operations with undo and trash** (`file_ops.dart`, `file_names.dart`), the DJ genre list (`genres.dart`), Serato crates, library and backups, health, settings, **cloud cache** (`cloud_cache.dart`), **vectors** (`embeddings.dart`), **audio hash** (`audio_sha.dart`) |
| `lib/services/cloud/` | `audio_snippet_service.dart`, `tag_race.dart` and `tag_match.dart` (the race and its matching rules), `gemini_cloud_service.dart`, `cloud_crew.dart` (the four stages), `discovery.dart` |
| `lib/services/files/` | `file_tools.dart`: plans and runs the six file tools |
| `lib/online/` | The HTTP client (`http_online.dart`), YouTube Music's replies and the Google prompts (`youtube_music.dart`), parsers, Windows Credential Manager (`credentials.dart`) |
| `lib/app/session.dart` | One open account with every service on it |
| `lib/ui/` | Screens: hubs, Home, Analyse, the tool pages, History & trash, Discovery, the Assistant panel, … |
| `assets/bin/` | `ffmpeg.exe` (git-ignored; `scripts/fetch_ffmpeg.ps1`) |

## Catalogue (`catalogue.sqlite3`)

The numbered schema continues from 1.x/2.x (`lib/core/migrations.g.dart`), so an existing library opens unchanged. 3.0 adds:

- `tracks.audio_sha256` — SHA-256 of the audio data only (ID3/FLAC/MP4 tags left out, whole file for other formats), computed when a file is (re)read by a scan, or by the Scout for tracks scanned before 3.0. Writing tags or renaming keeps it.
- `cloud_analysis_cache(audio_sha256 PK, gemini_model, bpm, half_or_double_bpm, camelot_key, musical_key, energy, primary_genre, subgenre, mood_tags_json, intro_end_sec, outro_start_sec, cue_points_json, analyzed_at)`.
- `track_embeddings(track_id PK = tracks.uid, audio_sha256, embedding_model, vector_blob = little-endian Float32List, updated_at)`. The track's stable `uid` is used so vectors survive rescans.

3.2 adds `tool_batches` and `tool_ops` (what the file tools did, step by step) and `serato_relinks` (moved files Serato's crates and library still have to follow).

**Hash-first:** after every scan, and in the Scout stage, any track whose `audio_sha256` is in the cache gets the cached energy, mood, intro/outro and cues at once, with no API call. The per-track `analysis` table is kept as the display/rules mirror (method = model id), so the Library, smart-crate rules and crate templates read the same columns as before.

## Cloud services

All are constructor-injected and behind small interfaces (`SnippetSource`, `Online`, `GeminiCloud`) so tests use fakes; none is called by tests.

- **AudioSnippetService** — finds `assets/bin/ffmpeg.exe` next to the executable (or in `data/flutter_assets/assets/bin/`, where Flutter bundles it), else `ffmpeg` on PATH; runs `ffmpeg -ss <30|5> -t 25 -i <file> -ac 1 -c:a libopus -b:a 64k -f ogg …` (plus an MP3 output when a vector is needed) via `Process.run`, reads the bytes and deletes the temporary folder.
- **TagRace** — asks the sources that are on at the same time and stops at the first with genre *and* year, waiting for YouTube Music or Google when the album is missing. When a tag is still missing, `googleTrack(fileName:)` searches again, thoroughly; its answer must match the tags or have its artist and title in the file name. An artist's usual genre only fills an empty genre. Answers are cached by artist and title. A source that refuses is off for the rest of the run; tracks Google could not be asked about stay open for the next one.
- **GeminiCloudService** — REST on `https://generativelanguage.googleapis.com/v1beta`, key in the `x-goog-api-key` header. JSON answers use `responseMimeType: application/json` with a strict `responseJsonSchema`; `thinkingLevel: low`. HTTP 429/5xx are retried with backoff.
  - A `analyzeAudioSnippet` — `gemini-3.8-flash`, inline `audio/ogg`.
  - B `fixNames` — `gemini-3.8-flash`, 40 file names per request → artist, title, mix.
  - C `generateTrackEmbedding` — `gemini-embedding-2:embedContent`, audio (`audio/mpeg`: the model takes MP3/WAV, not Ogg) + text in one content, 768 dimensions, normalised.
  - D `assistantChatAndActions` — `gemini-3.8-flash` with three function declarations (create_smart_crate, run_discovery_search, queue_cloud_analysis). Calls outside that allow-list are dropped; model turns are sent back verbatim (thought signatures kept) and tool calls are answered "shown to the DJ as an action card".

## The Cloud Analysis crew

`cloudCrewJob` runs in a background isolate (`JobsController`), so it can be paused and cancelled between tracks:

1. **Scout** — names from file names, Serato's BPM/key, missing audio hashes, cache hydration; works out which tracks need audio, metadata and vectors.
2. **Tag race** — see above; genre and year are replaced, album only filled, artist and title only on sure matches.
3. **Gemini Brain** — one snippet per distinct audio (copies share the answer): energy, mood, cues and the vector.
4. **Clerk** — cache, Suggestions with the apply mode, then queued file writes and Serato updates.

Progress messages are prefixed `[n/4]`, which the Analyse page turns into the stage list.

## File tools

Each tool is planned in a background isolate (`FilePlan`, nothing touched), reviewed in the UI, and carried out by `runPlan` through `FileOps`:

- A step is stored as `pending` before it happens. `FileOps.recover()` finishes the bookkeeping of a step a crash cut off, by looking at where the file is.
- Moves never overwrite. A trashed file goes to `<library or source folder>/_DJ Assistant Trash/<run>-<step>/…` on the same drive; the scanner and watcher skip that folder.
- The track row follows its file, so crates, ratings, cues and analysis stay. For a duplicate, crates get the copy that stays.
- Serato: `flushSeratoRelinks` applies moves to every crate and to `pfil` in `database V2` in one backed-up change, checked by reading it back. Tools refuse to start while Serato DJ runs; anything still waiting is retried every minute.
- Undo runs the steps backwards. Files a run created go to the trash, and only while the original still exists.

## Duplicates and Discovery

Vectors are loaded into memory and compared with plain Dart cosine similarity: duplicates are pairs ≥ 0.96; "tracks that fit this crate" ranks by similarity to the crate's mean vector. Discovery parses Spotify CSVs, YouTube titles and "Artist - Title" lines, matches them to the catalogue (exact base title/artist first), and sends the ambiguous ones to Gemini in batches to verify.

## Safety and privacy

Tag writes are verified (backup, identical audio hash, Serato tags byte for byte) and undoable; write-through is on by default and can be turned off. Serato's crates and library are written only while Serato DJ is closed and after a ZIP backup. Every online service is opt-in, says what it sends, and keys live in Windows Credential Manager.
