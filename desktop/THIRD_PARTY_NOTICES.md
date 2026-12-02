# Third-party notices

DJ Assistant Next includes software from others under their licences. The full
dependency list with licences is in `docs/DEPENDENCIES.md` and the lock files
(`Cargo.lock`, `package-lock.json`, `worker/requirements.txt`).

- SQLite — public domain.
- Symphonia (MPL-2.0) — source: https://github.com/pdeljanov/Symphonia
- Inter font (SIL Open Font License 1.1).
- NumPy (BSD-3-Clause).
- FFmpeg (LGPL; the bundled build is LGPL-3.0-or-later, with no GPL or
  non-free parts; `ffmpeg\BUILD.txt` states the exact licence) —
  bundled as a separate program, `ffmpeg\ffmpeg.exe`, used only to read audio.
  Its licence is `ffmpeg\LICENSE.txt` and `ffmpeg\BUILD.txt` names the exact
  build and source commit. The matching source is attached to each GitHub
  release (`ffmpeg-source-<commit>.tar.gz`) and is at
  https://github.com/FFmpeg/FFmpeg. You may replace `ffmpeg.exe` with your own
  build. Opus decoding is FFmpeg's own decoder (and libopus, BSD-3-Clause).
- Mutagen (GPL-2.0-or-later) — bundled in the analysis worker, which as a whole
  is therefore distributed under the GPL-2.0-or-later. Mutagen's source is
  attached to each GitHub release (`mutagen-1.48.1.tar.gz`) and is at
  https://github.com/quodlibet/mutagen ; the GPL text is
  `worker\djworker\MUTAGEN-LICENSE-GPL-2.0.txt`. The worker's own source is in `worker/`
  of https://github.com/DeeJayKyle/DJ-ASSISTANT-PRO . The rest of the app
  is a separate program that talks to the worker over pipes.
- PyInstaller bootloader (GPL-2.0 with bootloader exception).
- Tauri, React, lucide (MIT / Apache-2.0 / ISC).
