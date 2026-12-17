import 'dart:math' as math;
import 'dart:typed_data';

/// Fake-bitrate (transcode) check: a file sold or tagged as 320 kbps or
/// lossless that was made from a smaller MP3 has almost nothing above the
/// smaller file's cut-off (about 16 kHz for 128 kbps). The method and its
/// thresholds follow CrateMate (MIT, Zack Lagerstrom): the energy of the
/// 12–16 kHz band is compared with 16–20 kHz, averaged (Welch) over three
/// 10-second stretches at 25, 50 and 75 % of the track.
///
/// It is evidence, not proof: some masters roll off the top on purpose, so
/// the result is "suspect" or "likely fake", never a change to the file.

const transcodeFftSize = 8192;
const transcodeSampleRate = 44100;
const transcodeSegmentSeconds = 10;

/// Where the three stretches start, in seconds, for a track of [durationSec].
/// Empty for tracks under 15 seconds.
List<double> transcodeOffsets(double durationSec) {
  if (durationSec < 15) return const [];
  return [
    for (final pos in const [0.25, 0.5, 0.75])
      () {
        var o = math.max(0.0, durationSec * pos - transcodeSegmentSeconds / 2);
        if (o + transcodeSegmentSeconds > durationSec) {
          o = math.max(0.0, durationSec - transcodeSegmentSeconds);
        }
        return o;
      }(),
  ];
}

/// In-place radix-2 FFT of ([re], [im]); the length must be a power of two.
void fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i], ti = im[i];
      re[i] = re[j];
      im[i] = im[j];
      re[j] = tr;
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * math.pi / len;
    final wr = math.cos(ang), wi = math.sin(ang);
    final half = len >> 1;
    for (var i = 0; i < n; i += len) {
      var cr = 1.0, ci = 0.0;
      for (var k = 0; k < half; k++) {
        final a = i + k, b = a + half;
        final xr = re[b] * cr - im[b] * ci;
        final xi = re[b] * ci + im[b] * cr;
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
        final t = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = t;
      }
    }
  }
}

/// One stretch's (band ratio dB, cut-off kHz), or null when it is silent or
/// too quiet to judge.
(double, double)? analyseSegment(
  Float32List samples, {
  int sampleRate = transcodeSampleRate,
}) {
  const n = transcodeFftSize, hop = n ~/ 2;
  if (samples.length < n) return null;
  var peak = 0.0;
  for (final s in samples) {
    if (s.abs() > peak) peak = s.abs();
  }
  if (peak < 1e-6) return null;
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1));
  }
  final bins = n ~/ 2 + 1;
  final power = Float64List(bins);
  final re = Float64List(n), im = Float64List(n);
  var chunks = 0;
  for (var start = 0; start + n <= samples.length; start += hop) {
    for (var i = 0; i < n; i++) {
      re[i] = samples[start + i] * window[i];
      im[i] = 0;
    }
    fft(re, im);
    for (var k = 0; k < bins; k++) {
      power[k] += re[k] * re[k] + im[k] * im[k];
    }
    chunks++;
  }
  final db = Float64List(bins);
  for (var k = 0; k < bins; k++) {
    db[k] = 10 * math.log(power[k] / chunks + 1e-10) / math.ln10;
  }
  final hz = sampleRate / n;
  int bin(num f) => math.min(bins - 1, f ~/ hz);
  double mean(int a, int b) {
    var s = 0.0;
    for (var k = a; k <= b; k++) {
      s += db[k];
    }
    return s / (b - a + 1);
  }

  final ref = mean(bin(2000), bin(8000));
  if (ref < -60) return null;
  final bandA = mean(bin(12000), bin(16000));
  final bandB = mean(bin(16000), bin(20000));
  if (bandA < ref - 40) return null;
  // cut-off: the highest point where the smoothed spectrum is within 30 dB
  // of the 2–8 kHz level (centred moving average over about 500 Hz)
  final w = math.max(1, 500 ~/ hz);
  final threshold = ref - 30;
  var cutoffBin = bin(5000);
  for (var b = math.min(bins - 3, bin(21000)); b > bin(5000); b--) {
    var s = 0.0;
    var c = 0;
    for (var k = b - w ~/ 2; k < b - w ~/ 2 + w; k++) {
      if (k >= 0 && k < bins) {
        s += db[k];
        c++;
      }
    }
    if (s / c > threshold) {
      cutoffBin = b;
      break;
    }
  }
  return (bandA - bandB, cutoffBin * hz / 1000);
}

/// The median band ratio and median cut-off over the stretches, or null.
(double, double)? combineSegments(List<(double, double)> segs) {
  if (segs.isEmpty) return null;
  final r = [for (final s in segs) s.$1]..sort();
  final c = [for (final s in segs) s.$2]..sort();
  return (r[r.length ~/ 2], c[c.length ~/ 2]);
}

/// The bitrate a cut-off usually comes from.
int likelySourceKbps(double cutoffKhz) {
  for (final (k, kbps) in const [
    (20.0, 320),
    (19.0, 256),
    (17.5, 192),
    (16.5, 160),
    (15.5, 128),
    (14.0, 96),
  ]) {
    if (cutoffKhz >= k) return kbps;
  }
  return 64;
}

class TranscodeVerdict {
  const TranscodeVerdict(
    this.verdict,
    this.confidence,
    this.bandRatioDb,
    this.cutoffKhz,
  );

  /// 'ok', 'suspect' or 'likely_fake'.
  final String verdict;

  /// 0–100; 100 is surely genuine.
  final int confidence;
  final double bandRatioDb, cutoffKhz;
  int get likelyKbps => likelySourceKbps(cutoffKhz);

  String get label => switch (verdict) {
    'ok' => 'Genuine',
    'suspect' => 'Suspect',
    _ => 'Likely upscaled',
  };

  String explain(int? claimedKbps, bool lossless) {
    final claim = lossless ? 'lossless' : '${claimedKbps ?? '?'} kbps';
    return verdict == 'ok'
        ? 'Full high frequencies for $claim.'
        : 'Sold as $claim, but the sound stops near ${cutoffKhz.toStringAsFixed(1)} kHz '
              '(${bandRatioDb.toStringAsFixed(0)} dB less above 16 kHz), '
              'typical of about $likelyKbps kbps.';
  }
}

/// CrateMate's verdict for a band ratio, given what the file claims to be.
TranscodeVerdict classifyTranscode(
  double bandRatioDb,
  double cutoffKhz, {
  required int? claimedKbps,
  required bool lossless,
  bool vbr = false,
}) {
  final kbps = claimedKbps ?? 0;
  var (ok, fake) = lossless
      ? (8.0, 14.0)
      : kbps >= 256
      ? (10.0, 15.0)
      : kbps >= 192
      ? (14.0, 20.0)
      : (20.0, 30.0);
  var suspect = ok;
  if (vbr && !lossless) {
    ok += 2;
    suspect += 2;
    fake += 2;
  }
  final r = bandRatioDb;
  int conf;
  if (r <= ok) {
    conf = 95;
  } else if (r <= suspect + 2) {
    conf = 70 - ((r - ok) / math.max(suspect + 2 - ok, 0.1) * 30).toInt();
  } else if (r <= fake) {
    conf = 40 - ((r - suspect) / math.max(fake - suspect, 0.1) * 15).toInt();
  } else {
    conf = math.max(5, 25 - (r - fake) ~/ 2);
  }
  conf = conf.clamp(0, 100);
  // A lossy file whose cut-off fits its own bitrate is what it says it is
  // (a true 128 kbps MP3 stops near 16 kHz too); only a cut-off well below
  // what the bitrate would keep points to a smaller source.
  if (!lossless && kbps > 0 && likelySourceKbps(cutoffKhz) >= kbps * 0.75) {
    conf = math.max(conf, 90);
  }
  return TranscodeVerdict(
    conf >= 70
        ? 'ok'
        : conf >= 40
        ? 'suspect'
        : 'likely_fake',
    conf,
    bandRatioDb,
    cutoffKhz,
  );
}
