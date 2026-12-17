import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../../core/autopilot.dart';
import '../../core/catalogue.dart';
import '../../core/jobs.dart';
import '../../core/transcode.dart';
import 'audio_snippet_service.dart';
import 'throughput.dart';

/// Decodes [seconds] of [path] from [offset] to mono 44.1 kHz 32-bit float,
/// or null. Fakeable for tests.
typedef PcmDecoder = Future<Float32List?> Function(
  String path,
  double offset,
  int seconds,
);

/// [PcmDecoder] with ffmpeg (the bundled copy, else PATH).
PcmDecoder ffmpegDecoder([String? ffmpeg]) {
  final exe = ffmpeg ?? AudioSnippetService.locateFfmpeg();
  return (path, offset, seconds) async {
    if (exe == null) {
      throw SnippetException(
        'ffmpeg was not found, so the fake-bitrate check cannot run.',
      );
    }
    final r = await Process.run(exe, [
      '-hide_banner',
      '-v',
      'quiet',
      '-nostdin',
      '-ss',
      offset.toStringAsFixed(2),
      '-i',
      path,
      '-t',
      '$seconds',
      '-map',
      '0:a:0',
      '-ac',
      '1',
      '-ar',
      '$transcodeSampleRate',
      '-f',
      'f32le',
      '-acodec',
      'pcm_f32le',
      'pipe:1',
    ], stdoutEncoding: null).timeout(const Duration(seconds: 60));
    final out = r.stdout as List<int>;
    if (r.exitCode != 0 || out.length < transcodeFftSize * 4) return null;
    final b = Uint8List.fromList(out);
    return b.buffer.asFloat32List(0, b.length ~/ 4);
  };
}

/// Run the check by itself on new songs? On with Autopilot unless set.
bool autoTranscodeCheckOn(Catalogue cat) =>
    (cat.getSetting('auto_transcode_check') ??
        (autopilotOn(cat) ? '1' : '0')) ==
    '1';

/// Present audio tracks of [ids] (all when null) never checked, or changed
/// (other size) since.
List<int> transcodeDue(Catalogue cat, [List<int>? ids]) {
  final rows = cat.db.select(
    "SELECT t.id FROM tracks t LEFT JOIN transcode_check x ON x.track_id=t.id "
    "WHERE t.presence='present' AND t.read_status='ok' "
    "AND COALESCE(t.media_kind,'audio')<>'video' "
    'AND COALESCE(t.duration_ms,0)>=15000 '
    'AND (x.track_id IS NULL OR x.file_size<>t.file_size) ORDER BY t.id',
  );
  final want = ids?.toSet();
  return [
    for (final r in rows)
      if (want == null || want.contains(r['id'] as int)) r['id'] as int,
  ];
}

class TranscodeSummary {
  int checked = 0, suspect = 0, likelyFake = 0, unreadable = 0;
  String get summary => checked == 0
      ? ''
      : 'checked $checked file(s) for fake bitrates'
            '${likelyFake > 0 ? ': $likelyFake likely upscaled' : ''}'
            '${suspect > 0 ? '${likelyFake > 0 ? ',' : ':'} $suspect suspect' : ''}'
            '${likelyFake + suspect > 0 ? ' (see Health)' : ''}';
}

/// The three stretches of one file, analysed off the main isolate.
Future<TranscodeVerdict?> checkFile(
  String path,
  double durationSec, {
  required int? claimedKbps,
  required bool lossless,
  required PcmDecoder decode,
}) async {
  final segs = <(double, double)>[];
  for (final o in transcodeOffsets(durationSec)) {
    final pcm = await decode(path, o, transcodeSegmentSeconds);
    if (pcm == null) continue;
    final r = await Isolate.run(() => analyseSegment(pcm));
    if (r != null) segs.add(r);
  }
  final c = combineSegments(segs);
  if (c == null) return null;
  return classifyTranscode(
    c.$1,
    c.$2,
    claimedKbps: claimedKbps,
    lossless: lossless,
  );
}

/// Checks [ids] for fake bitrates, several files at once, and stores each
/// finding. Files are only read, never changed.
Future<TranscodeSummary> runTranscodeCheck(
  Catalogue cat,
  List<int> ids, {
  PcmDecoder? decode,
  JobProgress? progress,
  int? workers,
}) async {
  final dec = decode ?? ffmpegDecoder();
  final res = TranscodeSummary();
  progress?.total = ids.length;
  final width = workers ?? Platform.numberOfProcessors.clamp(2, 8);
  await runPool(
    ids,
    () => width,
    () async {
      return await progress?.checkpoint() ?? false;
    },
    (id) async {
      final rows = cat.db.select(
        'SELECT path, file_size, duration_ms, bitrate_kbps, lossless FROM tracks WHERE id=?',
        [id],
      );
      if (rows.isEmpty) return;
      final r = rows.first;
      TranscodeVerdict? v;
      try {
        v = await checkFile(
          r['path'] as String,
          ((r['duration_ms'] as int?) ?? 0) / 1000,
          claimedKbps: r['bitrate_kbps'] as int?,
          lossless: r['lossless'] == 1,
          decode: dec,
        );
      } on SnippetException {
        rethrow; // no ffmpeg: stop, every file would fail the same way
      } on Object {
        v = null;
      }
      res.checked++;
      if (v == null) {
        res.unreadable++;
      } else if (v.verdict == 'suspect') {
        res.suspect++;
      } else if (v.verdict == 'likely_fake') {
        res.likelyFake++;
      }
      cat.db.execute(
        'INSERT OR REPLACE INTO transcode_check '
        '(track_id, file_size, verdict, confidence, band_ratio_db, cutoff_khz, checked_at) '
        'VALUES (?,?,?,?,?,?,?)',
        [
          id,
          r['file_size'],
          v?.verdict ?? 'unknown',
          v?.confidence,
          v?.bandRatioDb,
          v?.cutoffKhz,
          nowMs(),
        ],
      );
      progress
        ?..message =
            'Fake-bitrate check: ${res.checked} of ${ids.length} files, '
            '${res.likelyFake} likely upscaled'
        ..tick(ok: v != null);
    },
  );
  return res;
}

/// The check over the whole library as a background job.
JobBody transcodeCheckJob(String dbPath) => (ctx) async {
  final cat = Catalogue.open(dbPath);
  try {
    final due = transcodeDue(cat);
    if (due.isEmpty) {
      ctx.message = 'Every song has been checked for fake bitrates.';
      return;
    }
    final s = await runTranscodeCheck(cat, due, progress: ctx);
    final m = s.summary.isEmpty ? 'Nothing was checked.' : '${s.summary}.';
    ctx
      ..message = m[0].toUpperCase() + m.substring(1)
      ..result = {
        'checked': s.checked,
        'suspect': s.suspect,
        'likely_fake': s.likelyFake,
      };
  } finally {
    cat.close();
  }
};
