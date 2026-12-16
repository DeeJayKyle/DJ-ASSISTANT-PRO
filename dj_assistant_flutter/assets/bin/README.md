# assets/bin

`ffmpeg.exe` goes here. It is not in Git: run

```powershell
./scripts/fetch_ffmpeg.ps1
```

from the repository root. It downloads the Windows x64 LGPL build of FFmpeg
from [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds), checks it
against the release's `checksums.sha256` (or a SHA-256 you pin with
`-Sha256`), and puts `ffmpeg.exe` and its licence here. Flutter bundles
the folder, so release builds find it at
`data/flutter_assets/assets/bin/ffmpeg.exe` next to the app.

DJ Assistant only uses it to cut a 25-second mono 64 kbps snippet of a track
(Ogg Opus for Gemini analysis, MP3 for Gemini Embedding) into a temporary
file, which is read and deleted at once. Your music files are only read.

On Linux and macOS development machines an `ffmpeg` on `PATH` is used.
