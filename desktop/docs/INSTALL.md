# Install, upgrade, back up, troubleshoot

## Install (preview builds)

DJ Assistant Next is not released. Preview installers come from the
"Desktop Next" GitHub Actions run on the rebuild branch (artifact
`dj-assistant-next-windows-unsigned`). The installer is **not code-signed**, so
Windows SmartScreen will warn ("Windows protected your PC" → More info → Run
anyway). It installs per user, next to DJ Assistant 2.x, under its own name and
data folder; it does not replace or update 2.x.

## Upgrade

Install a newer preview over the old one. The catalogue is upgraded by numbered
migrations; a catalogue made by a *newer* version is refused rather than
changed. This build never updates itself.

## Where things live

| What | Where |
|---|---|
| Catalogues | `%APPDATA%\com.deejaykyle.djassistant.next\` (`accounts.json`, `accounts\<id>\catalogue.sqlite3`) |
| Tag-write backups | `…\accounts\<id>\backups\` (verified copies of each file before a tag write) |
| Holding area (removed files) | `…\Removed files\<batch>\` |
| 2.x imports | `…\migration\<time>\source-copy.sqlite3`, `migrations.json` |
| Log | `%LOCALAPPDATA%\com.deejaykyle.djassistant.next\logs\dj-assistant-next.log` |
| API keys | Windows Credential Manager, entries ending in `DJ Assistant Next` |

## Back up

Close the app and copy the `com.deejaykyle.djassistant.next` folder. That is the
whole catalogue (crates, edits, analysis) plus file backups. Music files and
Serato data are yours and are only changed when you approve a change in Files.

## Restore

Close the app and put the folder back. To restore one file after a tag write,
use Files → History & undo (or copy it from `backups`).

## Troubleshooting

- **"Analysis worker unavailable"** – spectrum checks and deep tag reads pause;
  everything else works. Reinstall, or check antivirus quarantined
  `worker\djworker\djworker.exe`. Spectrum checks of non-WAV files need FFmpeg on
  `PATH` (not bundled in previews; see DEPENDENCIES.md).
- **A drive shows "offline (kept)"** – plug it in and rescan; tracks were kept.
- **"The file changed since the preview"** – another app changed it; preview again.
- **"Could not replace the file"** – close Serato (or the app holding the file) and retry.
- **Interrupted operations on Home** – open Files → Recovery: each step shows
  what is on disk now and what to do.
- **Couldn't open the catalogue** – the error names the folder; restore a backup
  of it, or move it aside to start fresh.
