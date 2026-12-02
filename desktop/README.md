# DJ Assistant Next (3.0 rebuild, preview)

A local-first Windows app for DJs: library, crates, analysis, reviewable
suggestions, duplicates, quality clues, safe file changes, read-only Serato
import and migration from DJ Assistant 2.x. **Not released.** It installs next
to 2.x under its own name and data folder and never touches 2.x's data.

- Shell: Tauri 2 (Rust) — the only part that touches the database or files.
- Core: `crates/dj-core` (SQLite catalogue, scanner, analysis, crates, rules,
  suggestions, journal, Serato readers, migration).
- UI: `ui/` (React 19 + TypeScript, Vite).
- Worker: `worker/` (Python, NumPy + Mutagen; JSON-lines protocol v1; optional).
- Online: `crates/dj-online` (all services off by default).

## Develop

```
npm ci
pip install -r worker/requirements.txt -r worker/requirements-dev.txt
cargo test -p dj-core -p dj-online          # Rust
python -m pytest worker/tests               # worker
npm run typecheck && npm test               # UI
npm run build:bridge && cargo build -p dj-devbridge && npm run e2e   # end-to-end
DJ_WORKER_SRC=worker npx tauri dev           # the desktop app (Windows)
```

Docs: `docs/` — ARCHITECTURE, INVENTORY, PARITY, CHECKLIST, TESTING,
PERFORMANCE, MIGRATION, INSTALL, RELEASE, DEPENDENCIES.
