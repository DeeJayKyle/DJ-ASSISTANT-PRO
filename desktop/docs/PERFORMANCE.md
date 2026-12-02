# Performance measurements

Measured with `crates/dj-core/examples/bench.rs` (release build) on synthetic
libraries from `scripts/synth_library.py`. These are **Linux sandbox** numbers;
Windows numbers have not been measured yet (see "Not measured").

**Hardware/conditions:** cloud Linux VM, 4 vCPU Intel Xeon @ 2.10 GHz, 15 GB RAM,
virtio disk (`/dev/vda`), warm OS file cache (files were just generated),
Rust 1.97 release build, SQLite (bundled) in WAL mode. Date: 2026-12-02.

## 20,000-track library (short tagged files, MP3/FLAC/M4A/Ogg/Opus mix)

| Measure | Result |
|---|---|
| Open empty catalogue (migrations 1–10) | 12 ms |
| First full scan, 20,000 files | 2.36 s (≈ 8,460 files/s) |
| Rescan with nothing changed | 0.45 s |
| Re-open catalogue + first page of 200 rows | 70 ms |
| Search/filter/sort, 7 query shapes × 20 runs (200-row pages, incl. text, accented text, genre+BPM range, decade + sort + deep offset) | p50 42 ms, p95 65 ms, max 84 ms |
| Catalogue size on disk | 22.8 MB |
| Peak memory (RSS) for the whole run | 45 MB |

The files are 2-second tones, so the scan measures tag reading and catalogue
writes, not large-file I/O. Real libraries on spinning or USB drives will scan
slower (disk-bound); the unchanged-rescan path only stats files.

## Analysis on realistic lengths

20 tracks, 4 minutes each, 320 kbps MP3 (tone + noise):
**7.3 s total (≈ 0.37 s per track, 2.7 tracks/s)**, peak RSS 311 MB with the
analysis pool running. Analysis runs in a bounded background queue that can be
paused and cancelled; the UI stays responsive (searches are served from a
separate connection).

## UI

- The track table is virtualised and fetches 200-row pages on demand, so the
  DOM holds only visible rows whatever the library size.
- Production UI bundle: 449 kB JS (134 kB gzip), 22 kB CSS.

## Not measured (yet)

- Windows timings (NTFS, Defender real-time scanning) and cold-cache scans.
- App window start-up time in the packaged Tauri app.
- Libraries above 20,000 tracks; the queries are indexed and paged, so growth
  should be gradual, but this is not verified.

## Reproduce

```
python scripts/synth_library.py /tmp/lib20k --tracks 20000
cargo run --release -p dj-core --example bench -- /tmp/lib20k /tmp/bench-data 300
```
