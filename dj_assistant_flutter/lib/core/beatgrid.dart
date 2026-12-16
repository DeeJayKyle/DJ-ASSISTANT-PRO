/// Beatgrid data model and tempo helpers. The grid itself only ever comes
/// from Serato's own analysis (read from the file's tags, never written):
/// DJ Assistant no longer measures beats on this computer. BPM, key, energy
/// and cue suggestions come from Gemini (see lib/services/cloud/).
class GridMarker {
  const GridMarker(this.ms, this.bpm, this.beat);

  /// Position of the marker's beat in the file.
  final int ms;
  final double bpm;

  /// Beat of the bar at the marker (1…4), counted from the downbeat.
  final int beat;

  Map<String, Object> toJson() => {'ms': ms, 'bpm': bpm, 'beat': beat};

  static GridMarker fromJson(Map m) => GridMarker(
    (m['ms'] as num).round(),
    (m['bpm'] as num).toDouble(),
    (m['beat'] as num?)?.toInt() ?? 1,
  );
}

class BeatGrid {
  BeatGrid({
    required this.bpm,
    required this.firstBeatMs,
    required this.downbeatMs,
    required this.stable,
    required this.beats,
    required this.markers,
    this.downbeatConfidence = 0,
    this.source = 'analysis',
  });

  /// Main tempo: of the whole track when [stable], else of the longest part.
  final double bpm;

  /// First grid line at or after the start of the file.
  final int firstBeatMs;

  /// First bar line (beat 1) at or after the start of the file.
  final int downbeatMs;
  final bool stable;

  /// Beats found in the audio.
  final int beats;
  final List<GridMarker> markers;
  final double downbeatConfidence;

  /// 'analysis' (this app) or 'serato' (read from the file's Serato tags).
  final String source;

  Map<String, Object> toJson() => {
    'bpm': bpm,
    'first_beat_ms': firstBeatMs,
    'downbeat_ms': downbeatMs,
    'stable': stable,
    'beats': beats,
    'downbeat_confidence': downbeatConfidence,
    'source': source,
    'markers': [for (final m in markers) m.toJson()],
  };

  static BeatGrid? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return BeatGrid(
        bpm: (j['bpm'] as num).toDouble(),
        firstBeatMs: (j['first_beat_ms'] as num).round(),
        downbeatMs:
            (j['downbeat_ms'] as num?)?.round() ??
            (j['first_beat_ms'] as num).round(),
        stable: j['stable'] == true,
        beats: (j['beats'] as num?)?.toInt() ?? 0,
        downbeatConfidence: (j['downbeat_confidence'] as num?)?.toDouble() ?? 0,
        source: (j['source'] as String?) ?? 'analysis',
        markers: [
          for (final m in (j['markers'] as List? ?? const []))
            if (m is Map) GridMarker.fromJson(m),
        ],
      );
    } on Object {
      return null;
    }
  }
}

/// Serato's BPM ranges (Setup → Analysis), plus 'auto' for this app's own
/// rule. A range folds half- and double-time readings into it.
const bpmRanges = {
  'auto': null,
  '58-115': (58.0, 115.0),
  '68-135': (68.0, 135.0),
  '78-155': (78.0, 155.0),
  '88-175': (88.0, 175.0),
};

/// Where each genre's tempo is usually counted (BPM, inclusive), most
/// specific first. A detected tempo outside the range is folded by ×2 or ÷2
/// when that lands inside it: whether a track is 87 or 174 BPM can't be
/// heard, but its genre settles it (drum & bass is 174, hip hop 87).
const genreTempoRanges = <(List<String>, double, double)>[
  (
    [
      'drum & bass',
      'drum and bass',
      'drum n bass',
      'dnb',
      'd&b',
      'jungle',
      'neurofunk',
      'liquid funk',
    ],
    160,
    185,
  ),
  (['footwork', 'juke'], 150, 170),
  (['hardstyle', 'hardcore', 'gabber', 'happy hardcore'], 145, 200),
  (['dubstep', 'riddim', 'brostep'], 135, 152),
  (['uk garage', 'ukg', '2-step', '2 step', 'speed garage'], 125, 140),
  (['jersey club'], 130, 145),
  (
    ['afro house', 'deep house', 'tech house', 'house', 'nu disco', 'nu-disco'],
    110,
    135,
  ),
  (['amapiano', 'gqom'], 100, 128),
  (['psytrance', 'trance'], 125, 150),
  (['techno'], 118, 150),
  (['baile funk', 'funk carioca'], 120, 140),
  (['moombahton'], 100, 118),
  (['reggaeton', 'dembow'], 85, 105),
  (['dancehall'], 78, 112),
  (
    ['afrobeats', 'afrobeat', 'afropop', 'afro pop', 'afroswing', 'naija'],
    88,
    120,
  ),
  (['hip hop', 'hip-hop', 'hiphop', 'rap', 'boom bap', 'drill'], 65, 115),
  (['r&b', 'rnb', 'r & b', 'neo soul', 'soul'], 58, 110),
  (['disco', 'funk'], 98, 135),
  (['reggae', 'dub'], 58, 100),
];

/// The tempo range for a genre tag, or null when it says nothing reliable.
(double, double)? genreTempoRange(String? genre) {
  if (genre == null) return null;
  final g = ' ${genre.toLowerCase().replaceAll(RegExp(r'[/_]'), ' ')} ';
  for (final (names, lo, hi) in genreTempoRanges) {
    for (final n in names) {
      // whole words only: "house" in "Afro House", not "lighthouse"
      if (RegExp('(^|[^a-z])${RegExp.escape(n)}([^a-z]|\$)').hasMatch(g)) {
        return (lo, hi);
      }
    }
  }
  return null;
}

/// [bpm] moved into its genre's range by ×2 / ÷2, or null when it is
/// already there, the genre is unknown, or no octave fits.
double? foldBpmForGenre(double bpm, String? genre) {
  final r = genreTempoRange(genre);
  if (r == null || bpm <= 0) return null;
  final (lo, hi) = r;
  if (bpm >= lo && bpm <= hi) return null;
  for (final f in const [2.0, 0.5, 4.0, 0.25]) {
    final v = bpm * f;
    if (v >= lo && v <= hi) return v;
  }
  return null;
}

double foldBpm(double bpm, String? range) {
  final r = bpmRanges[range];
  if (r == null || bpm <= 0) return bpm;
  final (lo, hi) = r;
  var v = bpm;
  while (v < lo) {
    v *= 2;
  }
  while (v > hi) {
    v /= 2;
  }
  return v < lo ? bpm : v;
}
