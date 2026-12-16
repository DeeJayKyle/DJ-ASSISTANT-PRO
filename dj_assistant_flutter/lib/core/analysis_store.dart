import 'dart:convert';

import 'beatgrid.dart';
import 'catalogue.dart';
import 'serato_tags.dart';

/// One track's audio analysis as the app shows it. Since 3.0 every estimate
/// comes from Gemini (`lib/services/cloud/`), cached by the audio's SHA-256
/// in `cloud_analysis_cache` and mirrored here per track so the Library,
/// rules and crate templates keep reading the same `analysis` columns.
///
/// Nothing is measured on this computer any more: there is no local BPM,
/// key, loudness, waveform or fingerprint detector. Serato's own beatgrid is
/// still read from the file (never written) when the DJ analysed the track
/// in Serato.
class AnalysisStore {
  AnalysisStore(this.cat);
  final Catalogue cat;

  Map<String, Object?>? get(int trackId) {
    final rows = cat.db.select(
      'SELECT method, version, analysed_at, status, error, bpm, bpm_confidence, bpm_alt, musical_key, camelot, '
      'key_confidence, energy, intro_end_ms, outro_start_ms, cues_json, warnings_json, duration_ms, '
      'beatgrid_json FROM analysis WHERE track_id=?',
      [trackId],
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    List<Object?> js(Object? s) {
      if (s == null) return const [];
      try {
        final v = jsonDecode(s as String);
        return v is List ? v : const [];
      } on FormatException {
        return const [];
      }
    }

    return {
      'method': r['method'],
      'version': r['version'],
      'analysed_at': r['analysed_at'],
      'status': r['status'],
      'error': r['error'],
      'bpm': r['bpm'],
      'bpm_confidence': r['bpm_confidence'],
      'bpm_alt': r['bpm_alt'],
      'key': r['musical_key'],
      'camelot': r['camelot'],
      'key_confidence': r['key_confidence'],
      'energy': r['energy'],
      'intro_end_ms': r['intro_end_ms'],
      'outro_start_ms': r['outro_start_ms'],
      'cues': js(r['cues_json']),
      'warnings': js(r['warnings_json']),
      'duration_ms': r['duration_ms'],
      'beatgrid': r['beatgrid_json'] == null
          ? null
          : jsonDecode(r['beatgrid_json'] as String),
    };
  }

  /// Serato's own beatgrid for a track (read from the file's tags, never
  /// written), or null when Serato has not analysed it.
  BeatGrid? beatgridFor(int trackId, String path) =>
      readSeratoAnalysis(path).beatgrid;

  /// Records a cloud analysis for [trackId]. [method] is the model id.
  void storeCloud(
    int trackId, {
    required String method,
    required String version,
    double? bpm,
    double? bpmAlt,
    String? musicalKey,
    String? camelot,
    int? energy,
    int? introEndMs,
    int? outroStartMs,
    List<Map<String, Object?>> cues = const [],
    List<String> warnings = const [],
  }) {
    final t = cat.db.select(
      'SELECT file_size, file_mtime, duration_ms FROM tracks WHERE id=?',
      [trackId],
    );
    if (t.isEmpty) return;
    cat.db.execute(
      'INSERT OR REPLACE INTO analysis (track_id, method, version, analysed_at, file_size, file_mtime, status, error, '
      'bpm, bpm_confidence, bpm_alt, musical_key, camelot, key_confidence, energy, intro_end_ms, outro_start_ms, '
      'cues_json, warnings_json, duration_ms) '
      "VALUES (?,?,?,?,?,?,'ok',NULL,?,?,?,?,?,?,?,?,?,?,?,?)",
      [
        trackId,
        method,
        version,
        nowMs(),
        t.first['file_size'],
        t.first['file_mtime'],
        bpm,
        bpm == null ? null : 0.8,
        bpmAlt,
        musicalKey,
        camelot,
        camelot == null ? null : 0.8,
        energy,
        introEndMs,
        outroStartMs,
        jsonEncode(cues),
        jsonEncode(warnings),
        t.first['duration_ms'],
      ],
    );
  }

  /// Records that the cloud analysis of [trackId] failed.
  void storeError(int trackId, String method, String error) {
    final t = cat.db.select(
      'SELECT file_size, file_mtime FROM tracks WHERE id=?',
      [trackId],
    );
    if (t.isEmpty) return;
    cat.db.execute(
      'INSERT OR REPLACE INTO analysis (track_id, method, version, analysed_at, file_size, file_mtime, status, error) '
      "VALUES (?,?,'cloud',?,?,?,'error',?)",
      [
        trackId,
        method,
        nowMs(),
        t.first['file_size'],
        t.first['file_mtime'],
        error,
      ],
    );
  }

  Map<String, Object?> summary() {
    final r = cat.db
        .select(
          "SELECT SUM(status='ok') AS ok, SUM(status='error') AS err FROM analysis",
        )
        .first;
    final present = cat.db
        .select(
          "SELECT COUNT(*) AS n FROM tracks WHERE presence='present' "
          "AND read_status='ok' AND media_kind IS NOT 'video'",
        )
        .first['n'];
    final ok = (r['ok'] as int?) ?? 0;
    return {
      'analysed': ok,
      'errors': r['err'] ?? 0,
      'pending': ((present as int? ?? 0) - ok).clamp(0, 1 << 31),
      'method': 'gemini',
    };
  }
}
