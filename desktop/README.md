# DJ Assistant 3 (rebuild)

A local-first Windows app for DJs: library, crates, analysis, reviewable
suggestions, duplicates, quality clues, safe file changes and read-only Serato
import. It is the update to DJ Assistant 2.x: it installs over 2.x in place and
brings the 2.x library over on first start (2.x data is only read).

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
