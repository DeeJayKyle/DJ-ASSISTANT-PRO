# Test results

Run on commit `a09cb10` (+ docs-only commits after it). Synthetic fixtures and
temporary folders only; no real music, Serato data or catalogue was used.

## Windows (GitHub Actions `windows-2022`, run 46845703860) — all passed

| Check | Result |
|---|---|
| `cargo test -p dj-core -p dj-online` | 49 lib + 17 library + 29 v1 + 2 worker-supervisor (real Python) + 14 + 5 online = **116 passed**, 0 failed (10 ignored: golden-file writers and live-network tests) |
| `pytest worker/tests` | **10 passed** |
| PyInstaller worker build + `hello` handshake from the packaged `djworker.exe` | passed (protocol 1, numpy 2.5.3, mutagen 1.48.1) |
| `tauri build --bundles nsis` | **built** `DJ Assistant Next_3.0.0-alpha.1_x64-setup.exe` (21.3 MiB), uploaded as artifact `dj-assistant-next-windows-unsigned` |

Not run on Windows: installing the installer and launching the app, the
browser e2e suite, UI unit tests, performance timings. The installer is
**unsigned** and FFmpeg is **not bundled** (CI had FFmpeg on PATH only for tests).

## Linux (GitHub Actions `ubuntu-24.04`, same run, and this sandbox) — all passed

| Check | Result |
|---|---|
| Rust tests (same set as Windows) | 116 passed |
| `pytest worker/tests` | 10 passed |
| `tsc` typecheck, `vite build` | passed |
| `vitest` | 8 passed |
| Playwright e2e against the real Rust core (dev bridge), 80-track synthetic library | **24/24 passed**: first run, scan, search, track details, smart crate with rules, crate-tree template, read-only default, analysis, worker spectrum, all 12 other pages render with no console errors, no horizontal overflow at 960×600 / 1280×800 / 1920×1080 / 2560×1440, light theme + reduced motion, Ctrl+K |

## What the key safety tests assert

- Tag writes: off by default; need explicit approval; refuse if the file changed
  since preview; verified backup; audio hash unchanged; Serato GEOB frames and
  every parsed cue, loop, colour and beatgrid marker unchanged; rollback; every
  attempt journalled.
- Journal: background connections never mark live work as interrupted; restore
  verifies the backup hash and refuses a tampered backup.
- Serato: `database V2` byte-identical after import; damaged files refused.
- Migration: source hash identical after dry run, import, rollback; counts verified.
- Suggestions: undo restores the exact previous value, keeps a newer edit.
