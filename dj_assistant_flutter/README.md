# DJ Assistant (Flutter)

The current DJ Assistant release: a local-first Windows app for organising, analysing and preparing a DJ library alongside Serato. See the [main README](../README.md) for what it does, how it keeps the library safe and how to install it.

## Develop

Flutter 3.47.9 (stable).

```bash
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos
flutter test
```

On Linux the tests need the desktop build tools CI installs (`libgtk-3-dev libx11-dev libxi-dev ninja-build clang cmake pkg-config`). The ffmpeg snippet test runs only when ffmpeg is on PATH.

## Layout

| Folder | What's in it |
|---|---|
| `lib/core/` | Catalogue, scanning, crates, suggestions and auto-prep, safe tag writing, file operations with undo, Serato crates and library, upgrades, exports |
| `lib/online/` | Every network call (off until each service is turned on) |
| `lib/services/cloud/` | ffmpeg snippets, the tag race, Gemini, the 4-stage crew and Discovery (ffmpeg.exe comes from `scripts/fetch_ffmpeg.ps1`, never committed) |
| `lib/services/files/` | The six file tools |
| `lib/ui/` | Screens and widgets |
| `test/` | Service, golden and screen-layout tests (synthetic files and temporary copies only) |
| `integration_test/` | Drives the real app on Linux and Windows |
| `installer/` | NSIS installer and the 1.8 → 2.x upgrade test |

`MIGRATION.md` maps the 1.x (Tauri/Rust) app onto this one. Generated files: `lib/core/migrations.g.dart` (`tool/gen_migrations.py`).
