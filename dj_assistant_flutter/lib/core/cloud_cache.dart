import 'dart:convert';

import 'analysis_store.dart';
import 'autopilot.dart';
import 'catalogue.dart';
import 'suggestions.dart';

/// A cue Gemini suggests (seconds into the track and a short label).
class SuggestedCue {
  const SuggestedCue(this.sec, this.label);
  final double sec;
  final String label;

  Map<String, Object?> toJson() => {'sec': sec, 'label': label};

  static SuggestedCue? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = j['sec'] ?? j['time_sec'] ?? j['seconds'];
    if (s is! num || s < 0) return null;
    final l = j['label'] ?? j['name'];
    return SuggestedCue(s.toDouble(), l is String ? l.trim() : 'Cue');
  }
}

/// What Gemini heard in a track, as stored in `cloud_analysis_cache`:
/// energy, mood, intro, outro and cues. (BPM and key are Serato's; genre
/// comes from the tag sources.)
class CloudAnalysis {
  const CloudAnalysis({
    required this.model,
    this.energy,
    this.moodTags = const [],
    this.introEndSec,
    this.outroStartSec,
    this.cues = const [],
    this.analyzedAt,
  });

  final String model;
  final double? introEndSec, outroStartSec;
  final int? energy;
  final List<String> moodTags;
  final List<SuggestedCue> cues;
  final int? analyzedAt;

  /// From Gemini's structured JSON (see GeminiCloudService). Out-of-range
  /// values are dropped rather than trusted.
  factory CloudAnalysis.fromModelJson(Map<String, Object?> j, String model) {
    double? num_(String k, double lo, double hi) {
      final v = j[k];
      if (v is! num) return null;
      final d = v.toDouble();
      return d >= lo && d <= hi ? d : null;
    }

    final e = j['energy'];
    return CloudAnalysis(
      model: model,
      energy: e is num ? e.round().clamp(1, 10) : null,
      moodTags: [
        for (final m in (j['mood_tags'] as List? ?? const []))
          if (m is String && m.trim().isNotEmpty) m.trim(),
      ].take(8).toList(),
      introEndSec: num_('intro_end_sec', 0, 3600),
      outroStartSec: num_('outro_start_sec', 0, 3600),
      cues: [
        for (final c in (j['suggested_cues'] as List? ?? const []))
          ?SuggestedCue.fromJson(c),
      ].take(8).toList(),
    );
  }

  static CloudAnalysis fromRow(Map<String, Object?> r) {
    List<Object?> js(Object? v) {
      if (v is! String) return const [];
      try {
        final x = jsonDecode(v);
        return x is List ? x : const [];
      } on FormatException {
        return const [];
      }
    }

    return CloudAnalysis(
      model: r['gemini_model'] as String,
      energy: r['energy'] as int?,
      moodTags: [for (final m in js(r['mood_tags_json'])) '$m'],
      introEndSec: (r['intro_end_sec'] as num?)?.toDouble(),
      outroStartSec: (r['outro_start_sec'] as num?)?.toDouble(),
      cues: [
        for (final c in js(r['cue_points_json'])) ?SuggestedCue.fromJson(c),
      ],
      analyzedAt: r['analyzed_at'] as int?,
    );
  }
}

/// How cloud findings reach the DJ's tags (Analysis → Analyse).
enum ApplyMode {
  /// Everything waits under Changes for the DJ to accept.
  review('review', 'Review first'),

  /// Empty fields are filled at once; replacing a value waits for review.
  fill('fill', 'Fill empty fields'),

  /// Empty fields are filled, genre and year are replaced, and sure artist
  /// and title corrections are made, all at once and all undoable.
  confident('confident', 'Automatic');

  const ApplyMode(this.id, this.label);
  final String id, label;

  static ApplyMode of(Catalogue cat) {
    final v = cat.getSetting('cloud_apply_mode');
    return ApplyMode.values.where((m) => m.id == v).firstOrNull ??
        (autopilotOn(cat) ? ApplyMode.confident : ApplyMode.review);
  }
}

/// Confidence (0–1) at which [ApplyMode.confident] replaces a filled value.
const confidentFix = 0.85;

/// Records [values] for [trackId] as suggestions from [source], then applies
/// what [mode] allows (as automatic changes, which Undo reverses). Returns
/// how many were applied.
///
/// [vetted] values already passed the tag sources' own rules (tag_match.dart),
/// so in [ApplyMode.confident] they are applied whatever is there now, and a
/// change of capitals alone counts as a change. A change the DJ undid is
/// never made again by itself.
int suggestAndApply(
  Catalogue cat,
  int trackId,
  Map<String, String?> values, {
  required String source,
  required String evidence,
  required double confidence,
  required ApplyMode mode,
  bool vetted = false,
}) {
  final cur = cat.db.select(
    'SELECT COALESCE(u.title, t.title) AS title, COALESCE(u.artist, t.artist) AS artist, '
    'COALESCE(u.album, t.album) AS album, COALESCE(u.genre, t.genre) AS genre, '
    'COALESCE(u.year, t.year) AS year, COALESCE(u.bpm, t.bpm_tag) AS bpm, '
    'COALESCE(u.musical_key, t.key_tag) AS key, u.version_label AS version_label, '
    'COALESCE(u.record_label, t.label) AS record_label '
    'FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
    [trackId],
  );
  if (cur.isEmpty) return 0;
  final row = cur.first;
  final sugg = SuggestionsService(cat);
  var applied = 0;
  for (final MapEntry(key: field, :value) in values.entries) {
    if (value == null || value.trim().isEmpty) continue;
    if (!suggestionFields.contains(field)) continue;
    final now = row[field];
    final current = now == null
        ? null
        : now is double
        ? rustNumber(now)
        : '$now'.trim().isEmpty
        ? null
        : '$now';
    insertSuggestion(
      cat,
      trackId,
      field,
      current,
      value,
      source,
      evidence,
      confidence,
      exact: vetted,
    );
    final auto = switch (mode) {
      ApplyMode.review => false,
      ApplyMode.fill => current == null,
      ApplyMode.confident =>
        current == null ||
            vetted ||
            (confidence >= confidentFix &&
                !(autopilotOn(cat) && protectedFields.contains(field))),
    };
    if (!auto) continue;
    final r = cat.db.select(
      "SELECT id FROM suggestions WHERE track_id=? AND field=? AND "
      "suggested_value=? AND source=? AND status='pending' "
      'AND id NOT IN (SELECT suggestion_id FROM suggestion_decisions '
      'WHERE undone_at IS NOT NULL)',
      [trackId, field, value.trim(), source],
    );
    if (r.isEmpty) continue;
    try {
      sugg.accept(r.first['id'] as int, by: 'auto');
      applied++;
    } on Object {
      // left for the DJ under Changes
    }
  }
  return applied;
}

/// The content-hash cache of Gemini audio analyses (`cloud_analysis_cache`).
class CloudCache {
  CloudCache(this.cat);
  final Catalogue cat;

  CloudAnalysis? get(String sha) {
    final r = cat.db.select(
      'SELECT * FROM cloud_analysis_cache WHERE audio_sha256=?',
      [sha],
    );
    return r.isEmpty ? null : CloudAnalysis.fromRow(r.first);
  }

  void put(String sha, CloudAnalysis a) {
    cat.db.execute(
      'INSERT OR REPLACE INTO cloud_analysis_cache (audio_sha256, gemini_model, energy, '
      'mood_tags_json, intro_end_sec, outro_start_sec, cue_points_json, analyzed_at) '
      'VALUES (?,?,?,?,?,?,?,?)',
      [
        sha,
        a.model,
        a.energy,
        jsonEncode(a.moodTags),
        a.introEndSec,
        a.outroStartSec,
        jsonEncode([for (final c in a.cues) c.toJson()]),
        a.analyzedAt ?? nowMs(),
      ],
    );
  }

  int get size =>
      cat.db.select('SELECT COUNT(*) AS n FROM cloud_analysis_cache').first['n']
          as int;

  /// Puts an analysis on [trackId]: energy, intro/outro, cues and mood. The
  /// BPM and key already there are left alone.
  void applyTo(int trackId, CloudAnalysis a) {
    AnalysisStore(cat).storeCloud(
      trackId,
      method: a.model,
      version: 'cloud',
      energy: a.energy,
      introEndMs: a.introEndSec == null
          ? null
          : (a.introEndSec! * 1000).round(),
      outroStartMs: a.outroStartSec == null
          ? null
          : (a.outroStartSec! * 1000).round(),
      cues: [
        for (final c in a.cues)
          {'label': c.label, 'ms': (c.sec * 1000).round()},
      ],
      warnings: [if (a.moodTags.isNotEmpty) 'Mood: ${a.moodTags.join(', ')}'],
    );
  }

  /// Tracks whose audio is already in the cache but not yet on the track
  /// (new files, renamed or re-tagged copies) get it now. Returns how many.
  int hydrateAll() {
    final rows = cat.db.select(
      'SELECT t.id, c.* FROM tracks t '
      'JOIN cloud_analysis_cache c ON c.audio_sha256=t.audio_sha256 '
      'LEFT JOIN analysis a ON a.track_id=t.id '
      "WHERE t.presence='present' AND (a.track_id IS NULL OR a.status<>'ok' "
      'OR a.analysed_at < c.analyzed_at)',
    );
    for (final r in rows) {
      applyTo(r['id'] as int, CloudAnalysis.fromRow(r));
    }
    return rows.length;
  }
}
