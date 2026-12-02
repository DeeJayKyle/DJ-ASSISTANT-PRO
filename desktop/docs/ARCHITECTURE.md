# Rebuild architecture

## Decision: revive the 1.x Rust core instead of starting from zero

The brief asks for React + TypeScript, Tauri + Rust, SQLite, a Python worker and
FFmpeg/Mutagen. DJ Assistant 1.x **was** a Tauri + Rust + React + SQLite app
(1.0–1.8.1), deleted from the tree in `0523b21` after the move to Flutter. Its Rust
core (`dj-core`, 18.9k lines) still compiles on Rust 1.97 and its 91 tests pass
(checked in this sandbox on 2 Dec 2026). The 2.x Flutter app was a line-by-line port
of it and its schema is identical up to migration 8 (checked programmatically:
2.7 adds only migration 9, `track_user.event`).

So the rebuild starts from that core, already reviewed and tested against the same
fixtures, and spends its effort on what 1.x lacked or 2.x added later: the Serato
readers, exact suggestion undo, the operation journal and recovery, the Python
worker, the migration path, a new interface, and Windows CI packaging.

Trade-off: 1.x code carries some features the DJ later removed (Studio, packs,
personal-files index). Those are removed from the rebuild's core, not hidden.

## Layout (`desktop/`)

```
desktop/
  Cargo.toml              Rust workspace
  crates/dj-core/         all logic: DB, scanner, rules, crates, analysis, suggestions,
                          duplicates, health, safe_write, organize, serato, migration,
                          worker supervisor, jobs. No network, no Tauri.
  crates/dj-online/       the only crate that opens sockets (MusicBrainz, Deezer,
                          Apple, AcoustID, Last.fm, AI providers). rustls, no OpenSSL.
  crates/dj-devbridge/    DEV ONLY loopback HTTP bridge so the UI runs in a browser
                          against the real core for Playwright tests. Not bundled.
  src-tauri/              desktop shell: `api` command → Session::dispatch, media
                          protocol, Credential Manager, worker sidecar path.
  ui/                     React 19 + TypeScript + Vite interface
  worker/                 Python analysis worker (protocol v1), tests, PyInstaller spec
  fixtures/               synthetic audio fixtures (generated, no real music)
  scripts/                fixture and benchmark generators, safety checks
  docs/                   inventory, parity, architecture, testing, performance, ...
```

## Process model

```
 WebView2 (React UI) ──invoke("api",{cmd,args})──▶ Tauri shell (Rust)
                                                     │ spawn_blocking
                                                     ▼
                                                 dj-core Session ──▶ SQLite (WAL)
                                                     │  background jobs (threads, bounded)
                                                     ├──▶ scanner / analysis / hashing
                                                     ├──▶ dj-online (only when a service is on)
                                                     └──▶ Python worker (stdin/stdout JSON lines)
```

- **Rust is the only authority** for the database and for any change to files.
  The UI cannot reach the filesystem: no `fs`, `shell` or `http` plugins, strict CSP.
- **The Python worker** runs as a child process with the music file paths it is
  given, opens them read-only, and returns JSON. It has no database handle and no
  write path. Results are validated in Rust (schema, ranges, finite numbers) before
  they are stored in `worker_results`.

## Worker protocol (v1)

One JSON object per line, UTF-8, both directions.

```
→ {"v":1,"id":"7","op":"hello"}
← {"v":1,"id":"7","ok":true,"result":{"protocol":1,"worker":"0.1.0","ops":["hello","spectrum","tags","sleep"],"ffmpeg":true,"numpy":"2.x"}}
→ {"v":1,"id":"8","op":"spectrum","args":{"path":"C:\\Music\\a.mp3","max_seconds":120}}
← {"v":1,"id":"8","ok":true,"result":{"cutoff_hz":16000,"sample_rate":44100,"confidence":0.8,...}}
← {"v":1,"id":"9","ok":false,"error":{"code":"decode_failed","message":"..."}}
```

Supervisor rules (`dj-core/src/worker.rs`): hello handshake with protocol check;
one request at a time per worker; per-request timeout (kill + restart); cancellation
kills the process; line length cap (1 MiB); malformed JSON, wrong `id` or `v`, or a
result failing validation → error for that job, worker restarted; 3 crashes within a
minute → worker marked unavailable with the reason, and the UI says which features
are off. Everything else in the app works without the worker.

## Data

- Data folder: `%APPDATA%\com.deejaykyle.djassistant.next` (separate from 2.7's
  `com.deejaykyle.djassistant`, so the rebuild can never open 2.7's catalogue in place).
- Schema: migrations 1–9 are identical to 2.7's, so imports are column-for-column.
  Migrations 10+ are the rebuild's own (journal, worker results, migration runs,
  suggestion undo, hidden tracks, Serato read-only snapshot).
- SQLite settings: WAL, `synchronous=NORMAL`, `foreign_keys=ON`,
  `trusted_schema=OFF`, `busy_timeout=10s`. Every statement binds its values; rule
  SQL is built from whitelisted fields and operators only.

## Safety model for file changes

All file-changing features are off by default (`organise_mode`, `tag_writing`).
Each operation goes through: plan → exact preview (token) → explicit approval →
per-file re-check (size, mtime, BLAKE3 against the preview) → free-space and
permission checks → verified backup or holding-area move → staged write to a temp
file → verify (audio hash unchanged, other tags byte-identical) → atomic rename →
journal row `committed` → verify → `verified`. Journal rows are written **before**
each step, so an interrupted run is found and reported at the next start.

## Networking and privacy

`dj-core` has no network dependencies (checked by `scripts/check-no-network.sh`).
All traffic is in `dj-online`, and every call first checks the service's `svc_*`
switch. AI and online services are opt-in and say what they send. Keys go to Windows
Credential Manager under the service name `DJ Assistant Next`.

## Updates

The rebuild ships **without** an auto-updater. 2.7's updater points at this
repository's releases; a second updater on the same channel could install one app
over the other. A separate channel needs the DJ's decision (see RELEASE.md).
