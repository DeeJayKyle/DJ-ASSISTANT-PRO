The Windows CI puts an LGPL FFmpeg build here (ffmpeg.exe, LICENSE.txt,
BUILD.txt with the exact source). It is not kept in git.
Local builds work without it; Opus and other formats the built-in
decoders cannot read then use an installed FFmpeg, or are skipped.
