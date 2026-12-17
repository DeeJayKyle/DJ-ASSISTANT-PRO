import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/health.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/core/transcode.dart';
import 'package:dj_assistant/services/cloud/audio_snippet_service.dart';
import 'package:dj_assistant/services/cloud/transcode_check.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

/// 10 s of many random tones between 100 Hz and [topHz], at 44.1 kHz.
Float32List tones(double topHz, {int seed = 1}) {
  final rnd = math.Random(seed);
  const n = transcodeSampleRate * transcodeSegmentSeconds;
  final out = Float32List(n);
  // evenly spread tones keep the spectrum flat up to topHz
  final freqs = [for (var f = 100.0; f < topHz; f += 37) f];
  final phases = [for (final _ in freqs) rnd.nextDouble() * 2 * math.pi];
  final amp = 0.5 / math.sqrt(freqs.length);
  for (var j = 0; j < freqs.length; j++) {
    final w = 2 * math.pi * freqs[j] / transcodeSampleRate;
    for (var i = 0; i < n; i++) {
      out[i] += amp * math.sin(w * i + phases[j]);
    }
  }
  return out;
}

final _full = tones(21000), _cut = tones(16000);

void main() {
  test('FFT finds a tone in its bin', () {
    final re = Float64List(64), im = Float64List(64);
    for (var i = 0; i < 64; i++) {
      re[i] = math.cos(2 * math.pi * 5 * i / 64);
    }
    fft(re, im);
    expect(re[5], closeTo(32, 1e-9));
    expect(re[3].abs() + im[3].abs(), lessThan(1e-9));
  });

  test('three stretches at 25, 50 and 75 %', () {
    expect(transcodeOffsets(10), isEmpty);
    expect(transcodeOffsets(200), [45, 95, 145]);
    expect(transcodeOffsets(16), [0, 3, 6]);
  });

  group('one stretch', () {
    final full = analyseSegment(_full)!;
    final cut = analyseSegment(_cut)!;

    test('full-band audio: little roll-off, cut-off near 21 kHz', () {
      expect(full.$1.abs(), lessThan(4));
      expect(full.$2, greaterThan(20));
    });

    test('audio cut at 16 kHz: a large drop, cut-off near 16 kHz', () {
      expect(cut.$1, greaterThan(20));
      expect(cut.$2, inInclusiveRange(15.5, 16.6));
      expect(likelySourceKbps(cut.$2), anyOf(128, 160));
    });

    test('silence is not judged', () {
      expect(analyseSegment(Float32List(transcodeSampleRate * 10)), isNull);
    });
  });

  group('verdicts (CrateMate thresholds)', () {
    test('a 320 kbps file cut at 16 kHz is likely upscaled', () {
      final v = classifyTranscode(30, 16, claimedKbps: 320, lossless: false);
      expect(v.verdict, 'likely_fake');
      expect(v.explain(320, false), contains('about 128 kbps'));
    });
    test('the same roll-off is normal for 128 kbps', () {
      // silence above the cut-off makes a huge ratio; the cut-off fits 128
      expect(
        classifyTranscode(70, 16.7, claimedKbps: 128, lossless: false).verdict,
        'ok',
      );
      expect(
        classifyTranscode(18, 16, claimedKbps: 128, lossless: false).verdict,
        'ok',
      );
    });
    test('lossless is held to the strictest line', () {
      expect(
        classifyTranscode(5, 21, claimedKbps: null, lossless: true).verdict,
        'ok',
      );
      expect(
        classifyTranscode(9, 19, claimedKbps: null, lossless: true).verdict,
        'suspect',
      );
      expect(
        classifyTranscode(16, 16, claimedKbps: null, lossless: true).verdict,
        'likely_fake',
      );
    });
    test('VBR gets 2 dB of slack', () {
      expect(
        classifyTranscode(11, 17, claimedKbps: 320, lossless: false).verdict,
        'suspect',
      );
      expect(
        classifyTranscode(
          11,
          17,
          claimedKbps: 320,
          lossless: false,
          vbr: true,
        ).verdict,
        'ok',
      );
    });
  });

  group('library', () {
    late Directory music;
    late Catalogue cat;
    setUp(() async {
      music = copyLibrary();
      cat = Catalogue.open(p.join(music.parent.path, 'catalogue.sqlite3'));
      RootsService(cat).add(music.path);
      await runScan(cat);
      // the fixtures are short: give them a length worth checking
      cat.db.execute(
        "UPDATE tracks SET duration_ms=200000, bitrate_kbps=320 WHERE read_status='ok'",
      );
    });
    tearDown(() {
      cat.close();
      music.parent.deleteSync(recursive: true);
    });

    test('findings are stored, shown under Health, checked once', () async {
      final ids = transcodeDue(cat);
      expect(ids, isNotEmpty);
      final fake = ids.first;
      final s = await runTranscodeCheck(
        cat,
        ids,
        workers: 3,
        decode: (path, offset, secs) async {
          final id =
              cat.db.select('SELECT id FROM tracks WHERE path=?', [
                    path,
                  ]).first['id']
                  as int;
          return id == fake ? _cut : _full;
        },
      );
      expect(s.checked, ids.length);
      expect(s.likelyFake, 1);
      expect(transcodeDue(cat), isEmpty);
      final h = HealthService(cat).health()['items'] as List;
      final item = h.firstWhere((i) => (i as dynamic).id == 'transcoded');
      expect((item as dynamic).count, 1);
      // a changed file is checked again
      cat.db.execute('UPDATE tracks SET file_size=file_size+1 WHERE id=?', [
        fake,
      ]);
      expect(transcodeDue(cat), [fake]);
    });
  });

  // A real round trip through ffmpeg: a 128 kbps MP3 re-encoded as 320.
  final ffmpeg = AudioSnippetService.locateFfmpeg(windows: false);
  test('ffmpeg: a 128 kbps MP3 re-saved as 320 kbps is caught', () async {
    final dir = Directory.systemTemp.createTempSync('dja-tc-');
    addTearDown(() => dir.deleteSync(recursive: true));
    Future<void> run(List<String> a) async {
      final r = await Process.run(ffmpeg!, [
        '-hide_banner',
        '-v',
        'error',
        '-y',
        ...a,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    final src = p.join(dir.path, 'noise.wav');
    await run([
      '-f',
      'lavfi',
      '-i',
      'anoisesrc=d=40:c=pink:r=44100:a=0.3',
      '-ac',
      '2',
      src,
    ]);
    final real = p.join(dir.path, 'real320.mp3');
    final small = p.join(dir.path, 'small128.mp3');
    final fake = p.join(dir.path, 'fake320.mp3');
    await run(['-i', src, '-c:a', 'libmp3lame', '-b:a', '320k', real]);
    await run(['-i', src, '-c:a', 'libmp3lame', '-b:a', '128k', small]);
    await run(['-i', small, '-c:a', 'libmp3lame', '-b:a', '320k', fake]);
    final dec = ffmpegDecoder(ffmpeg);
    final good = await checkFile(
      real,
      40,
      claimedKbps: 320,
      lossless: false,
      decode: dec,
    );
    final bad = await checkFile(
      fake,
      40,
      claimedKbps: 320,
      lossless: false,
      decode: dec,
    );
    final genuine128 = await checkFile(
      small,
      40,
      claimedKbps: 128,
      lossless: false,
      decode: dec,
    );
    expect(good!.verdict, 'ok');
    expect(genuine128!.verdict, 'ok');
    expect(bad!.verdict, 'likely_fake');
    expect(bad.cutoffKhz, lessThan(17.5));
  }, skip: ffmpeg == null ? 'ffmpeg not installed' : false);
}
