# DJ Assistant

A Windows app that helps a working DJ organise, analyse and prepare a music library alongside Serato DJ — **without risking the library**. Since 3.0 its analysis is **cloud-powered**: Google Gemini listens to a short snippet of each track and judges its tags against online music catalogues, while everything that protects your files (the catalogue, review-first Suggestions with Undo, the Safe Tag Writer, Serato reading) stays on your computer.

> **3.0 is an architectural rebuild.** The Flutter app in [`dj_assistant_flutter/`](dj_assistant_flutter/) is the only app. The legacy Tauri/React/Rust code, every local DSP detector (BPM, beatgrid, key, loudness, waveform, fingerprint), the audio decoders and the desktop-tagger integrations (OneTagger, beets, Picard, Mp3tag) are gone. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## What it does

The sidebar has three hubs with tabs: **Serato Crates** (Crates · Templates · Smart crates), **Metadata & Analysis** (Tracks · Analyse · Changes · Duplicates · Discovery · Health · Sources) and **Backups & Settings**. The app opens on **Home**, a bento overview. Ctrl+0 is Home, Ctrl+1…3 open the hubs, Ctrl+Tab switches tabs, Ctrl+K goes anywhere, **Ctrl+J opens the Assistant**.

**Cloud Analysis crew (Analyse tab)** — one button (and auto-prep after every scan) runs four pausable, cancellable stages with live progress. Since 3.1 the Librarian, Gemini and the Judge run together as a pipeline, Gemini requests widen by themselves to what your key's quota allows (6 at first, up to 24, halved on a "busy" answer), snippets are cut ahead on every core, and Judge batches of 60 run three at a time — big libraries finish in a fraction of the time:

1. **Scout** fills names from file names, reads Serato's own BPM and key, fingerprints each file's audio (SHA-256 of the audio data, tags left out) and applies every cache hit at once — a track whose audio was analysed before costs no API call, even renamed, re-tagged or copied.
2. **Librarian** asks the metadata services you switched on — **MusicBrainz**, **Deezer**, **Apple iTunes**, **Discogs**, **GetSongBPM**, **Last.fm** — each at its own fair-use speed, with exponential backoff. Deezer and Last.fm go first; GetSongBPM only when a track still lacks BPM or key; Apple and Discogs (with your Discogs token) when year, album or label are still open, MusicBrainz only after that. Answers are remembered by artist and title, so re-runs and copies ask nothing again.
3. **Gemini Brain** cuts a 25-second mono 64 kbps snippet with a bundled `ffmpeg.exe` (from 0:30, or 0:05 for tracks under 45 s), asks **`gemini-3.8-flash`** for BPM (with the half/double reading), Camelot and musical key, energy 1–10, genre and subgenre, mood, intro/outro and cue ideas, then runs the **Detective + Judge** over 60 tracks at a time to settle title, artist, version (Original Mix, Extended Mix, Radio Edit…), album, genre, year and label with a confidence and a one-line reason. **`gemini-embedding-2`** turns audio + metadata into a vector.
4. **Clerk** caches the analysis and files the findings as **Suggestions**, honouring your mode: *Review first*, *Fill empty fields* or *Apply confident fixes* (≥ 85 %, the default while Autopilot is on). With Autopilot it also embeds the release cover into files that have no picture (never replacing one, through the same verified write and backup as tag edits) and checks new songs for **fake bitrates**: files sold as 320 kbps or lossless that were made from a smaller MP3 show up under *Health → Possibly fake quality*. Both have buttons on the Analyse tab for the whole library.

**Autopilot (Settings → Library, on by default)** — watches your music folders, analyses new songs, applies confident fixes, fills empty fields from file names and keeps playlist crates up to date. A title or artist that is already filled is never replaced without your review. Every automatic change can be undone one by one or all at once. **Changes** groups waiting findings that agree ("genre → Afro House · Deezer · 312 tracks") so one click approves or rejects them all.

**Playlist links → crates (Discovery tab)** — paste a Spotify playlist or album link, a YouTube / YouTube Music playlist link, or a YouTube **DJ mix** (its timestamped tracklist is read from the description or top comments). DJ Assistant reads the song list (with your own Spotify app credentials or YouTube Data API key), matches it to your library and makes a crate in DJ Assistant and in Serato (under *Playlists*). Missing songs come with Beatport, Bandcamp, Traxsource, Apple Music and Amazon search links; once you buy them and they land in your library, they join both crates by themselves after the next scan, and saved links are read again once a day. DJ Assistant never downloads audio from Spotify or YouTube.

**Duplicates by name (Analysis → Duplicates)** — finds the same song saved twice under different names (co-artists in another order, *feat.* credits, typos), offline. A remix, edit or extended mix is never matched with the original. Nothing is deleted.

Cover art, the fake-bitrate check and duplicates by name follow methods from [CrateMate](https://github.com/zarrebarre/CrateMate) (MIT); the mix tracklist patterns follow CrateLoom (Apache-2.0). See `THIRD_PARTY_LICENSES.md`.

**Duplicates** — tracks that sound the same (cosine similarity ≥ 0.96 between Gemini Embedding vectors), whatever their names or formats, and **tracks that fit a crate**. Searched in memory on your computer.

**Discovery** — paste or import a Spotify CSV, YouTube playlist titles or any "Artist - Title" list to see which songs you already have (close matches verified by Gemini, which tells versions apart), make a crate of the matches, or find tracks like a seed (sound-alikes from your library plus Last.fm's similar tracks).

**Assistant (Ctrl+J)** — a right-hand chat with `gemini-3.8-flash` that can only *propose* Action Cards: create a smart crate, run a Discovery search, queue cloud analysis. Nothing runs until you press the card; it has no tool that changes files or settings.

**Still local, unchanged** — the catalogue (`catalogue.sqlite3`, same schema lineage as 1.x/2.x), crates, smart crates and templates, Serato `.crate` and `database V2` reading and crate export, review-first Suggestions with exact Undo, the Safe Tag Writer, Organise Files, Health, Serato backups, accounts, themes and keyboard shortcuts.

## Suggestions and Undo

Every finding — from file names, Serato, the cache, the Judge — is a suggestion with the current value, the suggested one, its source, evidence and confidence. Accept or reject one at a time or in batches. Accepting changes the catalogue (and the file, with write-through on); **Undo restores the exact previous value**. The apply mode is on the Analyse page:

| Mode | What the Clerk does |
|---|---|
| **Review first** (default) | Changes nothing. Every finding waits under Changes. |
| Fill empty fields | Fills empty fields at once; replacing a value waits for review. |
| Apply confident fixes | Also replaces values the Judge is at least 85 % sure of. |

## Write your changes into the music files

Settings → Changes to music files → **Write my changes into the music files** (off by default). With it on, every change to a track's title, artist, album, genre, year, BPM or key in DJ Assistant — your edits, the Health fixer, approved suggestions, the cloud crew's applied findings, and Undo — is also written into the file's own tags, so Serato, rekordbox and every other app see it. When you switch it on you can also write the values you changed earlier.

- Written in the background, one file at a time, through the safe tag writer: the file must be unchanged since it was read, a verified backup is made first, the audio must hash identically afterwards, and every other tag (Serato's cues, loops, beatgrids) must stay byte for byte.
- MP3 and FLAC get every field; M4A everything except BPM and key; WAV, AIFF, Ogg and video files are skipped (their values stay in DJ Assistant).
- Keys are written in your notation (Camelot "8A" or musical "Am").
- Clearing a value, or undoing a suggestion, puts back what the file said before DJ Assistant first wrote to it.
- Every write is in the change log with its backup and can be rolled back (Settings → Changes to music files, or Organise Files → History). The status bar says "Changes write to files" while it is on.

## Organise Files

Off by default, with its own switch (Settings → Changes to music files, or the Organise Files page). Libraries that already allowed file changes before 2.4 keep it available.

- **Nothing happens silently.** Every action opens a preview listing **every** item with a tick. Name conflicts and missing files are blocked; only ticked items run, after a second confirmation; each file is re-checked and skipped if it changed since the preview.
- **Verified and restorable.** Tag edits use the safe tag writer: per-file preview, a verified (BLAKE3) backup, Serato's cue and beatgrid data kept byte for byte, rollback from the change log. Renames and moves check each file's hash before and after. Removed and replaced files go to a **Removed files** area in the app's data folder, outside your music. Nothing is permanently deleted until you empty that area, after seeing the full list.
- **Undo.** History undoes one change or a whole batch; a replacement is always undone as a whole.
- **Serato warnings per track.** The preview reads, never writes, Serato's `database V2`, its crates and the cue, loop and beatgrid data in each file, and says which tracks Serato knows about. Renaming or moving those files breaks Serato's links until you use Serato's *Files → Relocate lost files*. A replacement with the same format keeps the file name, so Serato's crates still find it, but cues and beatgrids stored inside the old file don't carry over to the new one. The old file is kept.
- **Scope.** Work on tracks sent from the Library ("Organise…"), a crate, or every track.

Test on copies of your music first.

## Safety

- Music files are only read unless you turn on write-through or Organise Files (both off by default). ffmpeg only *reads* a file to cut its snippet into a temporary file that is deleted at once.
- Serato's databases, cues, beatgrids, history and settings are never written, and existing Serato crates are never changed. Every tag write keeps Serato's cue, loop and beatgrid tags byte for byte.
- The Assistant has no tool that changes, moves or deletes files, and cannot change settings; unknown tool calls from the model are dropped.

## Privacy

- No account and no telemetry. **Every online service is off by default** (update checks excepted, which send only the app version). Each says exactly what it sends next to its switch on the Analyse page and in Settings.
- **Gemini** (your own API key from [Google AI Studio](https://aistudio.google.com)) receives, per analysed track: a 25-second mono 64 kbps snippet, its file and folder name, its current tags and what the metadata services found. Results are cached by the audio's SHA-256, so a track is sent once. The Assistant receives your messages and a short library summary (track count, top genres, crate names).
- **MusicBrainz, Deezer, GetSongBPM, Last.fm** receive only artist and title text.
- API keys go to Windows Credential Manager (sent in a request header, never in a URL) and are never shown, logged or stored in the catalogue.
- `test/network_audit_test.dart` checks that nothing is sent until a service is on, and only to that service.

## Install (Windows 10/11, 64-bit)

1. Download `DJ-Assistant-<version>-windows-x64.zip` and `SHA256SUMS.txt` from Releases (built by `.github/workflows/build-windows.yml`).
2. Verify: `Get-FileHash .\DJ-Assistant-<version>-windows-x64.zip -Algorithm SHA256` and compare with `SHA256SUMS.txt`.
3. Unzip and run `dj_assistant.exe`. `ffmpeg.exe` is bundled. The build is **not code-signed**, so SmartScreen may warn.
4. Analyse → Google Gemini → **Add key**, then switch on the metadata services you want.

## Build from source

Flutter 3.47.9 (stable). On Windows, Visual Studio with the C++ desktop workload, and PowerShell 7.

```powershell
./scripts/fetch_ffmpeg.ps1        # verified LGPL ffmpeg.exe -> dj_assistant_flutter/assets/bin/
cd dj_assistant_flutter
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos
flutter test
flutter build windows --release
```

`ffmpeg.exe` is git-ignored; the script downloads the BtbN/FFmpeg-Builds LGPL build and checks its SHA-256 (pin one with `-Sha256`). On Linux/macOS development machines an `ffmpeg` on `PATH` is used. Gemini and the metadata services are tested with recorded responses and fakes; tests never call them. See [docs/TESTING.md](docs/TESTING.md) and [ROADMAP.md](ROADMAP.md).

## Known limitations

- Cloud analysis needs an internet connection and your own Gemini API key (Google's pricing and quotas apply). Offline, the library, crates, Serato tools and cached analyses keep working.
- Estimates from a 25-second snippet: half/double tempo and relative-key confusion can happen; intro/outro and cues for the full track are educated guesses. Serato's own analysis is preferred when present, and your values always win.
- Not yet hand-tested on a real Windows PC with a real library, real API keys and Serato.
- The build is not code-signed.

## Licence

MIT. Third-party licences: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md). The bundled ffmpeg is the LGPL build of FFmpeg (licence shipped beside it as `FFMPEG-LICENSE.txt`).
