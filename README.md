# DJ Assistant

A Windows app that helps a working DJ tag, organise and prepare a music library alongside Serato DJ, **without risking the library**. Google Search, YouTube Music and YouTube find the tags, Google Gemini hears energy and mood, and everything that protects your files (the catalogue, Changes with Undo, the safe tag writer, the trash) stays on your computer.

> **3.2 brings in the best of [CrateMate](https://github.com/zarrebarre/CrateMate)**: its tag sources and its file tools, with a new look. Deezer, iTunes, MusicBrainz, Discogs, Last.fm and GetSongBPM are gone. See [docs/RELEASE_NOTES_2.md](docs/RELEASE_NOTES_2.md).

> **3.0 is an architectural rebuild.** The Flutter app in [`dj_assistant_flutter/`](dj_assistant_flutter/) is the only app. The legacy Tauri/React/Rust code, every local DSP detector (BPM, beatgrid, key, loudness, waveform, fingerprint), the audio decoders and the desktop-tagger integrations (OneTagger, beets, Picard, Mp3tag) are gone. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## What it does

The sidebar has three hubs with tabs: **Serato Crates** (Crates · Templates · Smart crates), **Metadata & Analysis** (Tracks · Analyse · Changes · Duplicates · Discovery · Health · Sources · Import · Clean up · Rename · Convert · Genre folders) and **Backups & Settings** (Settings · Serato backups · History & trash). The app opens on **Home**, with the tools, a setup checklist and an overview. Ctrl+0 is Home, Ctrl+1…3 open the hubs, Ctrl+Tab switches tabs, Ctrl+K goes anywhere, **Ctrl+J opens the Assistant**.

**Analyse** — one button (and auto-prep after every scan) runs four pausable, cancellable stages with live progress:

1. **Scout** fills names from file names, reads Serato's own BPM and key, and fingerprints each file's audio (SHA-256 of the audio data, tags left out), so a track that was heard before costs no new Gemini call, even renamed or copied.
2. **Tag race** asks every source you switched on at the same time: **Google Search** (read by Gemini), **YouTube Music** and **YouTube**. The first with both a genre and a year wins. **Whatever is still missing is forced through Google**: a second, thorough search that tries several spellings, the file name and the big music sites. If Google can't be asked (quota, offline), the track is tried again on the next run.
3. **Gemini Brain** hears a 25-second mono snippet cut with the bundled `ffmpeg.exe` for energy, mood, intro/outro and cue ideas, and makes the vector for sound-alikes. BPM and key come from Serato and your file tags only.
4. **Clerk** writes the changes into your files and Serato, adds missing cover art and checks new songs for **fake bitrates**.

In *Automatic* mode genre and year are replaced (also ones you typed), empty albums are filled, and artist and title are corrected only on sure matches that drop no co-artist or mix name. Genres follow a fixed DJ list ("tech-house" → Tech House); other genres are kept as found. **Every change is listed under Changes and can be undone**, one by one or all at once. The Analyse page shows how often each source answered, matched and won.

**File tools** — each shows a preview with a tick per file, asks before it starts, and can be undone under *History & trash*:

| Tool | What it does |
|---|---|
| **Import music** | Copies new music into your library with clean "Artist - Title (Mix)" names, skipping songs you have. Drop a folder on the window to start. Originals are never touched |
| **Clean up source folder** | Trashes files in a downloads folder that your library already has. A better copy than yours is flagged, not ticked |
| **Remove duplicates** | Keeps the best copy (FLAC first) and trashes the rest. Remixes and edits count as different songs |
| **Batch rename** | Clean file names, read by Gemini or built from your tags |
| **Genre folders** | One folder per genre inside your library |
| **Convert FLAC to MP3** | 320 kbps with tags and cover, checked before the FLAC goes to the trash |

Crates, ratings, cues and analysis stay with the track, and **Serato's crates and library follow the file** (with a backup first, while Serato is closed). Nothing is overwritten. The trash is a `_DJ Assistant Trash` folder on the same drive that only you empty.

**Autopilot (Settings → Library, on by default)** — watches your music folders, analyses new songs, applies the automatic fixes above, fills empty fields from file names and keeps playlist crates up to date. Every automatic change can be undone one by one or all at once. **Changes** groups waiting findings that agree ("genre → Afro House · Google Search · 312 tracks") so one click approves or rejects them all.

**Playlist links → crates (Discovery tab)** — paste a Spotify playlist or album link, a YouTube / YouTube Music playlist link, or a YouTube **DJ mix** (its timestamped tracklist is read from the description or top comments). DJ Assistant reads the song list (with your own Spotify app credentials or YouTube Data API key), matches it to your library and makes a crate in DJ Assistant and in Serato (under *Playlists*). Missing songs come with Beatport, Bandcamp, Traxsource, Apple Music and Amazon search links; once you buy them and they land in your library, they join both crates by themselves after the next scan, and saved links are read again once a day. DJ Assistant never downloads audio from Spotify or YouTube.

The tag race, the file tools, cover art, the fake-bitrate check and duplicates by name follow methods from [CrateMate](https://github.com/zarrebarre/CrateMate) (MIT); the mix tracklist patterns follow CrateLoom (Apache-2.0). See `THIRD_PARTY_LICENSES.md`.

**Sound-alikes (Duplicates tab)** — tracks that sound the same (cosine similarity ≥ 0.96 between Gemini Embedding vectors), whatever their names or formats, and **tracks that fit a crate**. Searched in memory on your computer.

**Discovery** — paste or import a Spotify CSV, YouTube playlist titles or any "Artist - Title" list to see which songs you already have (close matches verified by Gemini, which tells versions apart), make a crate of the matches, or find tracks like a seed (sound-alikes from your own library).

**Assistant (Ctrl+J)** — a right-hand chat with `gemini-3.8-flash` that can only *propose* Action Cards: create a smart crate, run a Discovery search, queue cloud analysis. Nothing runs until you press the card; it has no tool that changes files or settings.

**Still local, unchanged** — the catalogue (`catalogue.sqlite3`, same schema lineage as 1.x/2.x), crates, smart crates and templates, Serato `.crate` and `database V2`, Changes with exact Undo, the safe tag writer, Health, Serato backups, accounts, themes and keyboard shortcuts.

## Changes and Undo

Every finding is a suggestion with the current value, the new one, its source and evidence. Accepting changes the catalogue (and the file, with write-through on); **Undo restores the exact previous value**. The mode is on the Analyse page:

| Mode | What happens |
|---|---|
| Review first | Changes nothing. Every finding waits under Changes. |
| Fill empty fields | Fills empty fields at once; replacing a value waits for review. |
| **Automatic** (default with Autopilot) | Also replaces genre and year, and artist and title on sure matches. |

## Write your changes into the music files

Settings → Changes to music files → **Write my changes into the music files** (on by default; turn it off to keep changes in DJ Assistant). With it on, every change to a track's title, artist, album, genre, year, BPM or key in DJ Assistant — your edits, the Health fixer, approved suggestions, automatic fixes, and Undo — is also written into the file's own tags, so Serato, rekordbox and every other app see it. When you switch it on you can also write the values you changed earlier.

- Written in the background, one file at a time, through the safe tag writer: the file must be unchanged since it was read, a verified backup is made first (you can turn backups off), the audio must hash identically afterwards, and every other tag (Serato's cues, loops, beatgrids) must stay byte for byte.
- MP3 and FLAC get every field; M4A everything except BPM and key; WAV, AIFF, Ogg and video files are skipped (their values stay in DJ Assistant).
- Keys are written in your notation (Camelot "8A" or musical "Am").
- Clearing a value, or undoing a suggestion, puts back what the file said before DJ Assistant first wrote to it.
- Every write is in the change log with its backup and can be rolled back (Settings → Changes to music files).

## Safety

- The file tools never overwrite and never delete. Files go to the trash, and only *Delete for good* (after a confirm) removes them, and only files the app put there.
- Every step is written down before it happens, so a run can be undone later, also after a crash.
- Tools that move files refuse to start while Serato DJ is open. Before every change to Serato's crates or library a ZIP backup is made (*Serato backups*). When a file moves, only its path changes in Serato's library; cues, beatgrids and history stay byte for byte.
- An import is not undone when the original is gone, so the last copy of a song never ends up in the trash.
- Every tag write keeps Serato's cue, loop and beatgrid tags byte for byte.
- The Assistant has no tool that changes, moves or deletes files, and cannot change settings.

## Privacy

- No account and no telemetry. **Every online service is off by default** (update checks excepted, which send only the app version). Each says exactly what it sends next to its switch on the Analyse page and in Settings.
- **Gemini** (your own API key from [Google AI Studio](https://aistudio.google.com)) receives, per analysed track: a 25-second mono 64 kbps snippet, its file and folder name and its current tags. Results are cached by the audio's SHA-256, so a track is sent once. The Assistant receives your messages and a short library summary (track count, top genres, crate names).
- **Google Search** (through your Gemini key) receives artist and title, and the file name without its folder when a second, thorough search is needed. Google may charge for searches above its free quota; the app shows the count before a first run on a whole library.
- **YouTube Music and YouTube** receive only artist and title text. No account is used.
- **Batch rename and Import** send only file names to Gemini, and only when that switch is on.
- API keys go to Windows Credential Manager (sent in a request header, never in a URL) and are never shown, logged or stored in the catalogue.
- `test/network_audit_test.dart` checks that nothing is sent until a service is on, and only to that service.

## Install (Windows 10/11, 64-bit)

1. Download `DJ-Assistant-<version>-windows-x64.zip` and `SHA256SUMS.txt` from Releases (built by `.github/workflows/build-windows.yml`).
2. Verify: `Get-FileHash .\DJ-Assistant-<version>-windows-x64.zip -Algorithm SHA256` and compare with `SHA256SUMS.txt`.
3. Unzip and run `dj_assistant.exe`. `ffmpeg.exe` is bundled. The build is **not code-signed**, so SmartScreen may warn.
4. Analyse → Google Gemini → **Add key**, then switch on your tag sources (or follow the checklist on Home).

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

`ffmpeg.exe` is git-ignored; the script downloads the BtbN/FFmpeg-Builds LGPL build and checks its SHA-256 (pin one with `-Sha256`). On Linux/macOS development machines an `ffmpeg` on `PATH` is used. Gemini and the tag sources are tested with recorded responses and fakes; tests never call them. See [docs/TESTING.md](docs/TESTING.md) and [ROADMAP.md](ROADMAP.md).

## Known limitations

- Tagging needs an internet connection; Google Search, energy and mood also need your own Gemini API key (Google's pricing and quotas apply). Offline, the library, crates, file tools and Serato tools keep working.
- YouTube Music has no official API. If YouTube changes or blocks it, that source is switched off for the run and Google carries on.
- Tracks Serato has not analysed have no BPM or key. Record labels are no longer looked up.
- A wrong match can replace a correct genre or year. Check *Changes* after a big run; everything there can be undone.
- Serato cues stored inside a FLAC may not carry over to its MP3; those files are flagged and not ticked.
- Not yet hand-tested on a real Windows PC with a real library, real API keys and Serato. **Try the file tools on a copy of your music first.**
- The build is not code-signed.

## Licence

MIT. Third-party licences: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md). The bundled ffmpeg is the LGPL build of FFmpeg (licence shipped beside it as `FFMPEG-LICENSE.txt`).
