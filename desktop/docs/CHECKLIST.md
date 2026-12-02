# Rebuild checklist (phase log)

Branch `claude/project-thread-hfbt9g`, app in `desktop/`. Linux = this sandbox;
Win CI = GitHub Actions `windows-2022` ("Desktop Next" workflow).

| Phase | Work | Checks run |
|---|---|---|
| 1. Inspect | INVENTORY.md (generations, 2.7 architecture, data to preserve, write-through-on-by-default finding), PARITY.md (48 rows), ARCHITECTURE.md | Legacy 1.x core rebuilt and its tests run (Linux) |
| 2. Protect | Separate dir, separate product name/identifier/data folder/keyring service, no updater, Flutter app and CI untouched | `git diff` shows no change outside `desktop/` and the new workflow |
| 3. Core & DB | 1.x Rust core revived and pruned (packs, studio, docs, quick prep removed); migrations 9–10 (2.7 tables, journal, worker results, migration runs, Serato tracks); newer schema refused; interrupted work marked once at app open | dj-core lib/integration tests (Linux, Win CI) |
| 4. Worker | Python worker, protocol v1, Rust supervisor (timeouts, cancel, crash restart, garbage → protocol error, disable after 3 crashes/min), spectrum + tags ops | pytest 10/10; Rust worker tests incl. real Python (Linux, Win CI) |
| 5. UI shell | React 19 + Vite, tokens for dark/light, accent, density, reduced motion; resizable assistant panel (open by default, hide, full width); command palette; shortcuts; context menus; toasts; error/empty/loading states | tsc, vitest 8/8, Playwright e2e |
| 6. Library | Virtualised paged table, search, filters, columns, details drawer with file / yours / estimate layers, artwork, notes, tags, colours, ratings, Serato cues | e2e |
| 7. Crates | Manual/smart, nested, rule builder (all/any, ranges, exclusions), duplicate-name warning, editable crate-tree templates with preview, hygiene, M3U8/CSV/Serato/rekordbox exports | crate_tree tests, e2e |
| 8. Suggestions | Review page; approve/edit/reject/batch; exact undo restores previous value | suggest undo test |
| 9. Analysis/quality | Analysis jobs (pause/cancel), spectrum clue list, low-bitrate list (128 default), store links, loudness-matched compare | e2e, unit (gain) |
| 10. Duplicates | Exact (hash) vs possible vs alternate with reasons; decisions only | existing core tests |
| 11. Safe file changes | Journal rows before each tag write/move; recovery page with on-disk checks, verified restore, dismiss; holding area; history/undo | journal tests, tag-write test asserts journal + Serato markers kept |
| 12. Serato | DB V2 strict read-only import, differences view, crate copy, Markers2/BeatGrid reading, export to chosen `_Serato_` without overwriting | serato_lib tests, v1 integration test |
| 13. Migration | Find → stage (hash) → dry run → approve → verify counts → rollback | migrate2x tests |
| 14. Perf | Bench harness, 20k synthetic library | PERFORMANCE.md |
| 15. Build | CI workflow: Linux checks + Windows tests, PyInstaller worker, NSIS installer artifact | see TESTING.md |
| 16. Docs | INSTALL, MIGRATION, RELEASE, DEPENDENCIES, TESTING, PERFORMANCE | — |

## Open items

- Opus analysis (Symphonia lacks Opus); Serato Autotags/DJ 4 history; rekordbox import; Gig Mode UI; Quick Prep; Discogs.
- Windows timings, signed installer, FFmpeg bundling decision, test against a real (copied) 2.7 catalogue by the owner.
