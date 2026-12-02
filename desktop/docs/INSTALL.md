# Install, upgrade, back up, troubleshoot

## Install and update from 2.x

DJ Assistant 3 **is the update to DJ Assistant 2.x**: same name, same install
folder (`%LOCALAPPDATA%\DJ Assistant`), same program (`dj_assistant.exe`), same
Start menu and desktop shortcuts, same Windows "Apps" entry. Install it over
2.x by running the installer, or let 2.x's own updater install it (Settings →
App updates in 2.x) once it is published as the latest release. The 2.x
program files are replaced; your data is not touched by the installer.

On its **first start**, it brings your 2.x library over automatically: every
2.x account, with the same names, music folders, tracks, ratings, notes, tags,
crates (with rules and nesting), analysis, suggestions, play history, saved
sets and **settings**. Each catalogue is copied with a hash check, verified
table by table, and the account you last used opens. A note at the top of the
app says what came over. The 2.x files are only read and stay as they were.
API keys saved in 2.x (Windows Credential Manager) are used as they are.

The installer is **not code-signed** yet, so Windows SmartScreen may warn
("Windows protected your PC" → More info → Run anyway).

## Updates

Settings → About → Check for updates. Updates come from the same signed
channel and key as 2.x, are only checked when you ask, and keep your data.

## Going back to 2.x

Install DJ Assistant 2.7.0 over this version. Its data folder was never
changed, so it opens your library exactly as you left it in 2.x (changes made
in version 3 stay in the `v3` folder).

## Where things live

| What | Where |
|---|---|
| Catalogues | `%APPDATA%\com.deejaykyle.djassistant\v3\` (`accounts.json`, `catalogue.sqlite3`, `accounts\<id>\catalogue.sqlite3`) |
| 2.x data (only read) | `%APPDATA%\com.deejaykyle.djassistant\` |
| Update from 2.x | `…\v3\upgraded-from-2x.json` (what came over), `…\v3\migration\<time>\source-copy.sqlite3` (verified copy of each 2.x catalogue) |
| Tag-write backups | `…\accounts\<id>\backups\` (verified copies of each file before a tag write) |
| Holding area (removed files) | `…\Removed files\<batch>\` |
| 2.x imports | `…\migration\<time>\source-copy.sqlite3`, `migrations.json` |
| Log | `%LOCALAPPDATA%\com.deejaykyle.djassistant\logs\dj-assistant.log` |
| API keys | Windows Credential Manager, entries ending in `.DJ Assistant` (shared with 1.x and 2.x) |

## Back up

Close the app and copy the `com.deejaykyle.djassistant\v3` folder. That is the
whole catalogue (crates, edits, analysis) plus file backups. Music files and
Serato data are yours and are only changed when you approve a change in Files.

## Restore

Close the app and put the folder back. To restore one file after a tag write,
use Files → History & undo (or copy it from `backups`).

## Troubleshooting

- **"Analysis worker unavailable"** – spectrum checks and deep tag reads pause;
  everything else works. Reinstall, or check antivirus quarantined
  `worker\djworker\djworker.exe` or `ffmpeg\ffmpeg.exe`. Opus analysis and
  spectrum checks of non-WAV files use the bundled FFmpeg.
- **A drive shows "offline (kept)"** – plug it in and rescan; tracks were kept.
- **"The file changed since the preview"** – another app changed it; preview again.
- **"Could not replace the file"** – close Serato (or the app holding the file) and retry.
- **Interrupted operations on Home** – open Files → Recovery: each step shows
  what is on disk now and what to do.
- **Couldn't open the catalogue** – the error names the folder; restore a backup
  of it, or move it aside to start fresh.
