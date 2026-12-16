import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Runs a program (Process.run's shape), so tests can fake ffmpeg.
typedef ProcessRunner = Future<ProcessResult> Function(
  String exe,
  List<String> args,
);

class SnippetException implements Exception {
  SnippetException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The audio sent to Gemini for one track: 25 seconds, mono, 64 kbps.
class AudioSnippet {
  const AudioSnippet({required this.opus, this.mp3, required this.startSec});

  /// Ogg Opus, for gemini-3.8-flash (`audio/ogg`).
  final Uint8List opus;

  /// MP3 of the same 25 seconds, for gemini-embedding-2 (which takes MP3
  /// and WAV only). Null unless asked for.
  final Uint8List? mp3;

  /// Where in the track the snippet starts.
  final int startSec;
}

/// Cuts the snippets Gemini hears. Fakeable for tests.
abstract interface class SnippetSource {
  Future<AudioSnippet> snippet(String path, {int? durationMs, bool mp3});
}

/// Snippet length in seconds.
const snippetSeconds = 25;

/// Where the snippet starts: 0:30 into the track, or 0:05 for tracks
/// shorter than 45 seconds (so the snippet still has music in it).
int snippetStart(int? durationMs) =>
    durationMs != null && durationMs < 45000 ? 5 : 30;

/// Slices snippets with a static `ffmpeg.exe` (scripts/fetch_ffmpeg.ps1
/// puts one in `assets/bin/`), via `Process.run`. The temporary files are
/// deleted as soon as their bytes are read; nothing else is written.
class AudioSnippetService implements SnippetSource {
  AudioSnippetService({this.ffmpegPath, ProcessRunner? run, this.temp})
    : _run = run ?? ((exe, args) => Process.run(exe, args));

  /// A specific ffmpeg; null finds the bundled one (see [locateFfmpeg]).
  final String? ffmpegPath;
  final ProcessRunner _run;

  /// Where temporary snippets go (the system temp folder by default).
  final Directory? temp;

  /// The ffmpeg to use: [ffmpegPath], else the bundled copy, else PATH.
  String get ffmpeg => ffmpegPath ?? locateFfmpeg() ?? _fail();

  Never _fail() => throw SnippetException(
    'ffmpeg was not found. Reinstall DJ Assistant, or put ffmpeg.exe in '
    'assets/bin next to the app or on PATH.',
  );

  /// The bundled `assets/bin/ffmpeg.exe` (next to the executable, or where
  /// Flutter puts assets: `data/flutter_assets/`), else `ffmpeg` on PATH.
  static String? locateFfmpeg({
    String? exeDir,
    Map<String, String>? env,
    bool windows = true,
  }) {
    final dir = exeDir ?? p.dirname(Platform.resolvedExecutable);
    final isWin = windows && Platform.isWindows;
    final name = isWin ? 'ffmpeg.exe' : 'ffmpeg';
    for (final c in [
      p.join(dir, 'assets', 'bin', 'ffmpeg.exe'),
      p.join(dir, 'data', 'flutter_assets', 'assets', 'bin', 'ffmpeg.exe'),
      if (!isWin) p.join(dir, 'assets', 'bin', 'ffmpeg'),
    ]) {
      if (File(c).existsSync()) return c;
    }
    final path = (env ?? Platform.environment)['PATH'] ?? '';
    for (final d in path.split(isWin ? ';' : ':')) {
      if (d.isEmpty) continue;
      final c = p.join(d, name);
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  /// ffmpeg's arguments for one snippet into [opusOut] (and [mp3Out]).
  static List<String> args(
    String input,
    int startSec,
    String opusOut, {
    String? mp3Out,
  }) => [
    '-hide_banner',
    '-loglevel',
    'error',
    '-nostdin',
    '-y',
    '-ss',
    '$startSec',
    '-t',
    '$snippetSeconds',
    '-i',
    input,
    '-map',
    '0:a:0',
    '-map_metadata',
    '-1',
    '-ac',
    '1',
    '-c:a',
    'libopus',
    '-b:a',
    '64k',
    '-f',
    'ogg',
    opusOut,
    if (mp3Out != null) ...[
      '-map',
      '0:a:0',
      '-map_metadata',
      '-1',
      '-ac',
      '1',
      '-c:a',
      'libmp3lame',
      '-b:a',
      '64k',
      '-f',
      'mp3',
      mp3Out,
    ],
  ];

  @override
  Future<AudioSnippet> snippet(
    String path, {
    int? durationMs,
    bool mp3 = false,
  }) async {
    if (!File(path).existsSync()) {
      throw SnippetException('the file is missing: $path');
    }
    final tmp = (temp ?? Directory.systemTemp).createTempSync('dja_snip_');
    final opusOut = p.join(tmp.path, 'snippet.ogg');
    final mp3Out = mp3 ? p.join(tmp.path, 'snippet.mp3') : null;
    final start = snippetStart(durationMs);
    try {
      final r = await _run(ffmpeg, args(path, start, opusOut, mp3Out: mp3Out));
      if (r.exitCode != 0) {
        final err = '${r.stderr}'.trim().split('\n').last;
        throw SnippetException(
          'ffmpeg could not read this file${err.isEmpty ? '' : ': $err'}',
        );
      }
      final opus = File(opusOut);
      if (!opus.existsSync() || opus.lengthSync() == 0) {
        throw SnippetException('ffmpeg made no audio (is the file silent?)');
      }
      return AudioSnippet(
        opus: opus.readAsBytesSync(),
        mp3: mp3Out == null || !File(mp3Out).existsSync()
            ? null
            : File(mp3Out).readAsBytesSync(),
        startSec: start,
      );
    } on ProcessException catch (e) {
      throw SnippetException('ffmpeg could not start: ${e.message}');
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // the OS cleans its temp folder
      }
    }
  }
}
