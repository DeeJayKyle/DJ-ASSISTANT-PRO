# Dependencies and licences

All versions are pinned (lock files committed). Checked 2026-12-02.

## Rust (Cargo.lock, 538 packages)

Almost all MIT and/or Apache-2.0 (also Zlib, ISC, BSD-3, Unicode-3.0, Unlicense,
CC0). Notable:
- **MPL-2.0** (file-level copyleft; fine for a closed or open app, changes to
  those files must stay MPL): `symphonia*` 0.5.5 (audio decoding), `cssparser`,
  `selectors`, `dtoa-short` (Tauri/WebView tooling), `option-ext`.
- `r-efi` is triple-licensed MIT/Apache/LGPL; used under MIT/Apache.
- No GPL Rust dependencies.
Key crates: tauri 2, rusqlite 0.41 (bundled SQLite, public domain), lofty 0.25
(tags), symphonia 0.5 (decode), rustfft, ebur128, rusty-chromaprint, blake3,
notify, keyring (Credential Manager).

## UI (npm, runtime)

react/react-dom 19.3.1 (MIT), @tauri-apps/api 2.12.4 and plugins (MIT/Apache),
lucide-react 1.67.0 (ISC), @fontsource-variable/inter 5.3.0 (font: **OFL-1.1**).
Dev only: vite 7.3.7, typescript 5.9.3, vitest 3.2.7, playwright 1.63.0, jsdom.

## Python worker

- numpy 2.5.3 (BSD-3-Clause)
- **mutagen 1.48.1 (GPL-2.0-or-later)**. The worker is a separate process that
  talks JSON over pipes, but it is *distributed* in the installer, so the
  bundled worker is GPL-covered. Each release ships mutagen's licence and
  attaches the exact mutagen source (`mutagen-1.48.1.tar.gz`); the worker's own
  source is in this public repository. The main app stays MIT: it only talks to
  the worker over pipes. If GPL ever becomes unacceptable, replace the `tags` op
  (the app works without it: tag reading uses lofty in Rust).
- PyInstaller 6.22.3 (GPL-2.0 with a bootloader exception that permits
  distributing bundled apps) – build only.

## External programs

- **FFmpeg (LGPL build, bundled in the Windows installer)** as a separate
  `ffmpeg.exe`, run only to read audio: Opus analysis, and spectrum checks of
  non-WAV files. CI downloads the BtbN win64 LGPL build, refuses it if it was
  configured with `--enable-gpl` or `--enable-nonfree`, records the build and
  source commit in `ffmpeg/BUILD.txt`, and the release attaches that exact
  source. Without it (developer builds) an FFmpeg on `PATH` or `DJ_FFMPEG` is
  used, or those formats are skipped.

## Online services (all off by default)

MusicBrainz, Deezer and Apple (iTunes Search) catalogues, Spotify, GetSongBPM,
YouTube Data API, AcoustID, Last.fm, and AI providers. Each needs the user to
switch it on, and the Settings page shows exactly what it sends.
