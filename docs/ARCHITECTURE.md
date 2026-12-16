# Architecture (3.x, cloud analysis)

DJ Assistant 3.x is one Flutter + pure Dart Windows app (`dj_assistant_flutter/`). There is no Rust, no C++ audio DSP and no Tauri/React code: audio understanding comes from Google Gemini, ground truth from online music catalogues, and everything that keeps a DJ's library safe stays local.

```
            ┌──────────────── this computer ────────────────┐           ┌──────── online, opt-in ────────┐
 music ──►  │ scanner ─► SHA-256 of the audio ─► catalogue.sqlite3 │ ◄──────► │ MusicBrainz · Deezer ·           │
 files      │      │                 ▲   cloud_analysis_cache      │ artist + │ GetSongBPM · Last.fm             │
 (read)     │      ▼                 │   track_embeddings          │ title    └──────────────────────────────────┘
            │ ffmpeg.exe ─► 25 s mono 64k Opus/MP3 (temp, deleted)  │ ───────► ┌──────────────────────────────────┐
            │ Suggestions + Undo ─► Safe Tag Writer ─► files        │ snippet, │ generativelanguage.googleapis.com│
            │ Serato .crate / database V2 (read; new crates only)   │ names,   │ gemini-3.8-flash                 │
            └───────────────────────────────────────────────────────┘ tags     │ gemini-embedding-2               │
                                                                               └──────────────────────────────────┘
```

## Layout

| Folder | What's in it |
|---|---|
| `lib/core/` | Catalogue and migrations, scanner, tags, crates and rules, Suggestions, Safe Tag Writer, file write-through, Organise Files, Serato readers/exporter, health, settings, **cloud cache** (`cloud_cache.dart`), **vectors** (`embeddings.dart`), **audio hash** (`audio_sha.dart`) |
| `lib/services/cloud/` | `audio_snippet_service.dart`, `online_metadata_service.dart`, `gemini_cloud_service.dart`, `cloud_crew.dart` (the four stages), `discovery.dart` |
| `lib/online/` | The metadata services' HTTP client (`http_online.dart`), parsers, Windows Credential Manager (`credentials.dart`) |
| `lib/app/session.dart` | One open account with every service on it |
| `lib/ui/` | Screens: hubs, Analyse, Duplicates, Discovery, the Assistant panel, … |
| `assets/bin/` | `ffmpeg.exe` (git-ignored; `scripts/fetch_ffmpeg.ps1`) |

## Catalogue (`catalogue.sqlite3`)

The numbered schema continues from 1.x/2.x (`lib/core/migrations.g.dart`), so an existing library opens unchanged. 3.0 adds:

- `tracks.audio_sha256` — SHA-256 of the audio data only (ID3/FLAC/MP4 tags left out, whole file for other formats), computed when a file is (re)read by a scan, or by the Scout for tracks scanned before 3.0. Writing tags or renaming keeps it.
- `cloud_analysis_cache(audio_sha256 PK, gemini_model, bpm, half_or_double_bpm, camelot_key, musical_key, energy, primary_genre, subgenre, mood_tags_json, intro_end_sec, outro_start_sec, cue_points_json, analyzed_at)`.
- `track_embeddings(track_id PK = tracks.uid, audio_sha256, embedding_model, vector_blob = little-endian Float32List, updated_at)`. The track's stable `uid` is used so vectors survive rescans.

**Hash-first:** after every scan, and in the Scout stage, any track whose `audio_sha256` is in the cache gets the cached BPM, key, energy, genre, intro/outro and cues at once, with no API call. The per-track `analysis` table is kept as the display/rules mirror (method = model id), so the Library, smart-crate rules and crate templates read the same columns as before.

## Cloud services

All are constructor-injected and behind small interfaces (`SnippetSource`, `Online`, `GeminiCloud`) so tests use fakes; none is called by tests.

- **AudioSnippetService** — finds `assets/bin/ffmpeg.exe` next to the executable (or in `data/flutter_assets/assets/bin/`, where Flutter bundles it), else `ffmpeg` on PATH; runs `ffmpeg -ss <30|5> -t 25 -i <file> -ac 1 -c:a libopus -b:a 64k -f ogg …` (plus an MP3 output when a vector is needed) via `Process.run`, reads the bytes and deletes the temporary folder.
- **OnlineMetadataService** — MusicBrainz (1 request/s, descriptive User-Agent), Deezer, GetSongBPM (`X-API-KEY` header), Last.fm (`track.getInfo`, `track.getSimilar`), asked concurrently; each provider keeps its own throttle in `HttpOnline`, and failures that look like rate limits or network trouble are retried with exponential backoff. Returns one `MetadataCandidate` shape per provider.
- **GeminiCloudService** — REST on `https://generativelanguage.googleapis.com/v1beta`, key in the `x-goog-api-key` header. JSON answers use `responseMimeType: application/json` with a strict `responseJsonSchema`; `thinkingLevel: low`. HTTP 429/5xx are retried with backoff.
  - A `analyzeAudioSnippet` — `gemini-3.8-flash`, inline `audio/ogg`.
  - B `reconcileMetadataBatch` — `gemini-3.8-flash`, 30 tracks per request (Detective + Judge): title, artist, version, album, genre, year, label, confidence 0–100, evidence.
  - C `generateTrackEmbedding` — `gemini-embedding-2:embedContent`, audio (`audio/mpeg`: the model takes MP3/WAV, not Ogg) + text in one content, 768 dimensions, normalised.
  - D `assistantChatAndActions` — `gemini-3.8-flash` with three function declarations (create_smart_crate, run_discovery_search, queue_cloud_analysis). Calls outside that allow-list are dropped; model turns are sent back verbatim (thought signatures kept) and tool calls are answered "shown to the DJ as an action card".

## The Cloud Analysis crew

`cloudCrewJob` runs in a background isolate (`JobsController`), so it can be paused and cancelled between tracks:

1. **Scout** — names from file names, Serato's BPM/key, missing audio hashes, cache hydration; works out which tracks need audio, metadata and vectors.
2. **Librarian** — `OnlineMetadataService.lookup` for tracks whose tags are incomplete (4 at a time).
3. **Gemini Brain** — one snippet per distinct audio (copies share the answer), analysis + vector (3 at a time), then the Judge in batches.
4. **Clerk** — cache, Suggestions through `suggestAndApply` with the apply mode (Review first / Fill empty fields / Apply confident fixes ≥ 85 %), then queued file writes through the Safe Tag Writer and Serato updates, as before.

Progress messages are prefixed `[n/4]`, which the Analyse page turns into the stage list.

## Duplicates and Discovery

Vectors are loaded into memory and compared with plain Dart cosine similarity: duplicates are pairs ≥ 0.96; "tracks that fit this crate" ranks by similarity to the crate's mean vector. Discovery parses Spotify CSVs, YouTube titles and "Artist - Title" lines, matches them to the catalogue (exact base title/artist first), and sends the ambiguous ones to Gemini in batches to verify.

## Safety and privacy

Unchanged from 2.x: files are only read unless write-through or Organise Files is on; every tag write is verified (backup, identical audio hash, Serato tags byte for byte) and undoable; Serato's own files are never written. Every online service is opt-in, says what it sends, and keys live in Windows Credential Manager.
