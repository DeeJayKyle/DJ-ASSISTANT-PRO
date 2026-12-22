import 'catalogue.dart';
import 'limits.dart';
import 'library.dart';
import 'library_edit.dart';
import 'text.dart';

/// Fields a suggestion may target (1.x `suggest::FIELDS`).
const suggestionFields = [
  'title',
  'artist',
  'album',
  'genre',
  'year',
  'original_year',
  'bpm',
  'key',
  'version_label',
  'record_label',
];

/// The `track_user` column behind each suggestion field.
const suggestionColumns = {
  'title': 'title',
  'artist': 'artist',
  'album': 'album',
  'genre': 'genre',
  'year': 'year',
  'original_year': 'original_year',
  'bpm': 'bpm',
  'key': 'musical_key',
  'version_label': 'version_label',
  'record_label': 'record_label',
};

/// Records (or refreshes) a pending suggestion. Nothing is written to files; the
/// DJ accepts suggestions into the catalogue. Ignored when the value is empty or
/// already the current one (capitals and accents aside, unless [exact]).
void insertSuggestion(
  Catalogue cat,
  int trackId,
  String field,
  String? current,
  String value,
  String source,
  String evidence,
  double confidence, {
  bool exact = false,
}) {
  if (!suggestionFields.contains(field) || value.trim().isEmpty) return;
  if (current != null &&
      (exact
          ? current.trim() == value.trim()
          : fold(current.trim()) == fold(value.trim()))) {
    return;
  }
  cat.db.execute(
    'INSERT INTO suggestions (track_id, field, current_value, suggested_value, source, evidence, confidence, status, created_at) '
    "VALUES (?,?,?,?,?,?,?,'pending',?) "
    'ON CONFLICT(track_id, field, suggested_value, source) DO UPDATE SET current_value=excluded.current_value, '
    'evidence=excluded.evidence, confidence=excluded.confidence',
    [
      trackId,
      field,
      current,
      value.trim(),
      source,
      evidence,
      confidence.clamp(0.0, 1.0),
      nowMs(),
    ],
  );
}

/// A number as Rust's `{}` prints it ("140", "180.5"), so stored text matches 1.x.
String rustNumber(double v) => (v == v.truncateToDouble() && v.abs() < 1e15)
    ? v.toInt().toString()
    : v.toString();

class SuggestionException implements Exception {
  SuggestionException(this.message);
  final String message;
  @override
  String toString() => message;
}

class Suggestion {
  Suggestion(Map<String, Object?> r)
    : id = r['id'] as int,
      trackId = r['track_id'] as int,
      track = r['track'] as String,
      field = r['field'] as String,
      currentValue = r['current_value'] as String?,
      suggestedValue = r['suggested_value'] as String,
      source = r['source'] as String,
      evidence = r['evidence'] as String?,
      confidence = (r['confidence'] as num?)?.toDouble(),
      status = r['status'] as String,
      createdAt = r['created_at'] as int;
  final int id, trackId, createdAt;
  final String track, field, suggestedValue, source, status;
  final String? currentValue, evidence;
  final double? confidence;
}

/// The fields auto-prep may fill in the catalogue.
const autoFields = [
  'bpm',
  'key',
  'title',
  'artist',
  'album',
  'genre',
  'year',
  'original_year',
  'record_label',
  'version_label',
];

const knownGenres = [
  'afrobeats',
  'afrobeat',
  'afro house',
  'amapiano',
  'house',
  'deep house',
  'tech house',
  'techno',
  'hip hop', //
  'hip-hop',
  'rap',
  'r&b',
  'rnb',
  'pop',
  'dancehall',
  'reggae',
  'reggaeton',
  'latin',
  'soca',
  'gospel',
  'jazz',
  'soul',
  'funk',
  'disco',
  'drum & bass',
  'dnb',
  'dubstep',
  'trap',
  'edm',
  'garage',
  'uk garage',
  'kwaito',
  'gqom',
  'bongo flava',
  'zouk',
  'kizomba',
  'rock',
  'country',
  'ambient',
  'lounge',
  'throwbacks',
  'open format',
];

String _stripTrackNumber(String s) {
  final t = s.trimLeft();
  var digits = 0;
  while (digits < t.length &&
      t.codeUnitAt(digits) >= 48 &&
      t.codeUnitAt(digits) <= 57) {
    digits++;
  }
  if (digits >= 1 && digits <= 3) {
    final rest = t.substring(digits).replaceFirst(RegExp(r'^[.)\-_ ]+'), '');
    if (rest.isNotEmpty && rest.length < t.length) return rest;
  }
  return t;
}

/// What a file name says: artist and title, and the key and BPM DJ tools
/// (Mixed In Key and similar) often put in front ("8A - 128 - Artist - Title").
class ParsedName {
  const ParsedName(this.artist, this.title, {this.camelot, this.bpm});
  final String artist, title;
  final String? camelot;
  final double? bpm;
}

/// Bracketed or trailing download junk, never part of a title.
final _junk = RegExp(
  r'\s*[(\[]\s*(official\s+(music\s+)?(video|audio|visuali[sz]er|lyric\s+video)|'
  r'lyrics?(\s+video)?|audio|visuali[sz]er|hq|hd|4k|\d{2,3}\s*kbps|'
  r'free\s+download|out\s+now|music\s+video)\s*[)\]]',
  caseSensitive: false,
);
final _site = RegExp(
  r'\s*[(\[]?\s*(www\.)?[a-z0-9-]+\.(com|net|org|co|io|ng|za|me)\b\s*[)\]]?',
  caseSensitive: false,
);
final _seps = RegExp(r'\s+[-–—]\s+');
final _camelotPrefix = RegExp(
  r'^(1[0-2]|[1-9])\s*([AB])\s*[-–—]\s*',
  caseSensitive: false,
);
final _bpmPrefix = RegExp(
  r'^(\d{2,3}(?:\.\d)?)\s*(?:bpm)?\s*[-–—]\s*',
  caseSensitive: false,
);
final _energyPrefix = RegExp(
  r'^energy\s*\d{1,2}\s*[-–—]\s*',
  caseSensitive: false,
);
final _sidePrefix = RegExp(r'^[A-D][1-9]\s*[-–—.]\s*');

/// A track number: "07.", "7)", "07 -", or a zero-padded "07 " (so "50 Cent"
/// and "8A" are left alone).
final _trackPrefix = RegExp(r'^(\d{1,3}\s*[.)]|\d{1,3}\s+[-–—]|0\d{1,2}\s)\s*');

/// Parses "Artist - Title (Version)" file names: strips track numbers,
/// vinyl sides ("A1 -"), key/BPM/energy prefixes, download junk ("(Official
/// Video)", "[HQ]", web addresses) and "Artist - Album - 03 - Title" album
/// paths. Versions in brackets ("(Extended Mix)", "(Clean)") are kept.
ParsedName? parseFileName(String stem) {
  var s = stem.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  s = s.replaceAll(_junk, '').replaceAll(_site, ' ').trim();
  String? camelot;
  double? bpm;
  for (var guard = 0; guard < 4; guard++) {
    final before = s;
    if (_camelotPrefix.firstMatch(s) case final m?) {
      camelot = '${m[1]}${m[2]!.toUpperCase()}';
      s = s.substring(m.end);
    }
    if (_bpmPrefix.firstMatch(s) case final m?) {
      final v = double.parse(m[1]!);
      if (v >= 55 && v <= 210) {
        bpm = v;
        s = s.substring(m.end);
      }
    }
    if (_energyPrefix.firstMatch(s) case final m?) s = s.substring(m.end);
    if (_sidePrefix.firstMatch(s) case final m?) s = s.substring(m.end);
    if (_trackPrefix.firstMatch(s) case final m?) s = s.substring(m.end);
    if (s == before) break;
  }
  final parts = s.split(_seps).map((x) => x.trim()).toList();
  if (parts.length < 2 || parts.any((x) => x.isEmpty)) return null;
  var artist = parts.first, title = parts.sublist(1).join(' - ');
  // "Artist - Album - 03 - Title": the title follows the track number
  final num = parts.indexWhere((x) => RegExp(r'^\d{1,3}$').hasMatch(x), 1);
  if (num > 0 && num < parts.length - 1) {
    title = parts.sublist(num + 1).join(' - ');
  }
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(artist)) return null;
  artist = artist.trim();
  title = title.trim();
  if (artist.isEmpty || title.isEmpty) return null;
  return ParsedName(artist, title, camelot: camelot, bpm: bpm);
}

/// "Artist - Title (Version)" style file names (1.x `parse_filename`, made
/// stricter: see [parseFileName]).
(String, String)? parseFilename(String stem) {
  final p = parseFileName(stem);
  return p == null ? null : (p.artist, p.title);
}

/// A year in brackets, "(2019)" or "[2019]", between 1900 and 2100.
int? yearIn(String s) {
  final m = RegExp(r'[(\[](\d{4})[)\]]').allMatches(s);
  for (final x in m) {
    final y = int.parse(x.group(1)!);
    if (y >= 1900 && y <= 2100) return y;
  }
  return null;
}

/// Waiting suggestions that agree: one field, one value, one source.
class SuggestionGroup {
  const SuggestionGroup(
    this.field,
    this.value,
    this.source,
    this.count,
    this.minConfidence,
    this.maxConfidence,
  );
  final String field, value, source;
  final int count;
  final double minConfidence, maxConfidence;
}

class SuggestionsService {
  SuggestionsService(this.cat);
  final Catalogue cat;

  List<Suggestion> list({String? status, int? trackId, int? limit}) => cat.db
      .select(
        "SELECT s.id, s.track_id, COALESCE(COALESCE(u.artist, t.artist) || ' — ', '') || COALESCE(u.title, t.title, t.file_name) AS track, "
        's.field, s.current_value, s.suggested_value, s.source, s.evidence, s.confidence, s.status, s.created_at '
        'FROM suggestions s JOIN tracks t ON t.id=s.track_id LEFT JOIN track_user u ON u.track_id=t.id '
        'WHERE (? IS NULL OR s.status=?) AND (? IS NULL OR s.track_id=?) '
        "ORDER BY s.status='pending' DESC, s.confidence DESC, s.id${sqlLimit(limit)}",
        [status, status, trackId, trackId],
      )
      .map(Suggestion.new)
      .toList();

  Map<String, int> counts() => {
    for (final r in cat.db.select(
      'SELECT status, COUNT(*) AS n FROM suggestions GROUP BY status',
    ))
      r['status'] as String: r['n'] as int,
  };

  /// Accepts a suggestion (optionally edited) into the catalogue; other pending
  /// suggestions for the same field are superseded. The catalogue's previous
  /// value is kept in `suggestion_decisions`, so [undo] can restore it exactly.
  /// [by] is 'you' for the DJ's own approvals and 'auto' for auto-prep.
  void accept(int id, {String? edited, String by = 'you'}) {
    final rows = cat.db.select(
      'SELECT track_id, field, suggested_value FROM suggestions WHERE id=?',
      [id],
    );
    if (rows.isEmpty) throw SuggestionException('suggestion not found');
    final r = rows.first;
    final trackId = r['track_id'] as int, field = r['field'] as String;
    final v = edited?.trim() ?? r['suggested_value'] as String;
    if (v.isEmpty) throw SuggestionException('value is empty');
    double num(String s) =>
        double.tryParse(s) ??
        (throw SuggestionException("'$s' is not a number"));
    final patch = switch (field) {
      'title' ||
      'artist' ||
      'album' ||
      'genre' ||
      'key' ||
      'version_label' ||
      'record_label' => {field: v},
      'year' || 'original_year' => {field: num(v).toInt()},
      'bpm' => {'bpm': num(v)},
      _ => throw SuggestionException('unknown field'),
    };
    final (had, previous) = _override(trackId, field);
    LibraryService(cat).updateUserFields([trackId], patch);
    final (_, applied) = _override(trackId, field);
    final now = nowMs();
    cat.db.execute(
      "UPDATE suggestions SET status='accepted', decided_at=? WHERE id=?",
      [now, id],
    );
    cat.db.execute(
      'INSERT OR REPLACE INTO suggestion_decisions(suggestion_id, track_id, field, had_override, previous_value, applied_value, decided_by, at) '
      'VALUES (?,?,?,?,?,?,?,?)',
      [id, trackId, field, had ? 1 : 0, previous, applied, by, now],
    );
    cat.db.execute(
      "UPDATE suggestions SET status='rejected', decided_at=? WHERE track_id=? AND field=? AND status='pending' AND id<>?",
      [now, trackId, field, id],
    );
  }

  /// The DJ's own (catalogue) value for [field] on a track, as stored text, and
  /// whether a `track_user` row existed.
  (bool, String?) _override(int trackId, String field) {
    final col = suggestionColumns[field];
    if (col == null) throw SuggestionException('unknown field');
    final r = cat.db.select(
      'SELECT $col AS v FROM track_user WHERE track_id=?',
      [trackId],
    );
    if (r.isEmpty) return (false, null);
    final v = r.first['v'];
    return (true, v?.toString());
  }

  /// Who decided an accepted suggestion: 'you', 'auto', or null when it was
  /// accepted before decisions were recorded (no exact undo possible).
  Map<int, String> decidedBy(Iterable<int> ids) {
    final list = ids.toList();
    if (list.isEmpty) return const {};
    final out = <int, String>{};
    for (var i = 0; i < list.length; i += 500) {
      final part = list.sublist(i, (i + 500).clamp(0, list.length));
      for (final r in cat.db.select(
        'SELECT suggestion_id, decided_by FROM suggestion_decisions WHERE undone_at IS NULL AND suggestion_id IN (${List.filled(part.length, '?').join(',')})',
        part,
      )) {
        out[r['suggestion_id'] as int] = r['decided_by'] as String;
      }
    }
    return out;
  }

  /// Undoes an accepted suggestion: the catalogue value goes back to exactly what
  /// it was before (or the file's own tag, if there was no catalogue value), and
  /// the suggestion is pending again. Refused when the value has been changed
  /// since, so a later edit is never overwritten.
  void undo(int id) {
    final rows = cat.db.select(
      "SELECT d.track_id, d.field, d.previous_value, d.applied_value FROM suggestion_decisions d "
      "JOIN suggestions s ON s.id=d.suggestion_id WHERE d.suggestion_id=? AND d.undone_at IS NULL AND s.status='accepted'",
      [id],
    );
    if (rows.isEmpty) {
      throw SuggestionException(
        'This was accepted before DJ Assistant kept the previous value, so it can\'t be undone exactly. Edit the track instead.',
      );
    }
    final r = rows.first;
    final trackId = r['track_id'] as int, field = r['field'] as String;
    final (_, now) = _override(trackId, field);
    if (now != r['applied_value']) {
      throw SuggestionException(
        'The $field has been changed since this was accepted, so it was left as it is.',
      );
    }
    final prev = r['previous_value'] as String?;
    Object? value = prev;
    if (prev != null) {
      if (field == 'year' || field == 'original_year') {
        value = int.tryParse(prev);
      } else if (field == 'bpm') {
        value = double.tryParse(prev);
      }
    }
    LibraryService(cat).updateUserFields([trackId], {field: value});
    final t = nowMs();
    cat.db.execute(
      "UPDATE suggestions SET status='pending', decided_at=NULL WHERE id=?",
      [id],
    );
    cat.db.execute(
      'UPDATE suggestion_decisions SET undone_at=? WHERE suggestion_id=?',
      [t, id],
    );
  }

  /// Accepts each of [ids] (still pending ones only). Returns (accepted, failed).
  /// Waiting changes that say the same thing about many tracks (same field,
  /// value and source), biggest first: one decision for all of them.
  List<SuggestionGroup> pendingGroups({int min = 2, int limit = 12}) => [
    for (final r in cat.db.select(
      'SELECT field, suggested_value AS v, source, COUNT(*) AS n, '
      'MIN(confidence) AS lo, MAX(confidence) AS hi FROM suggestions '
      "WHERE status='pending' GROUP BY field, suggested_value, source "
      'HAVING COUNT(*) >= ? ORDER BY n DESC, field, v LIMIT ?',
      [min, limit],
    ))
      SuggestionGroup(
        r['field'] as String,
        r['v'] as String,
        r['source'] as String,
        r['n'] as int,
        (r['lo'] as num?)?.toDouble() ?? 0,
        (r['hi'] as num?)?.toDouble() ?? 0,
      ),
  ];

  /// The waiting suggestions of one [pendingGroups] group.
  List<int> groupIds(SuggestionGroup g) => [
    for (final r in cat.db.select(
      "SELECT id FROM suggestions WHERE status='pending' AND field=? "
      'AND suggested_value=? AND source=? ORDER BY id',
      [g.field, g.value, g.source],
    ))
      r['id'] as int,
  ];

  (int, int) acceptMany(Iterable<int> ids) => _many(ids, (id) {
    if (!_stillPending(id)) return false;
    accept(id);
    return true;
  });

  (int, int) rejectMany(Iterable<int> ids) => _many(ids, (id) {
    if (!_stillPending(id)) return false;
    reject(id);
    return true;
  });

  (int, int) undoMany(Iterable<int> ids) => _many(ids, (id) {
    undo(id);
    return true;
  });

  /// Undoes every change auto-prep made that is still in place and unchanged.
  (int, int) undoAuto() => undoMany(
    cat.db
        .select(
          "SELECT d.suggestion_id FROM suggestion_decisions d JOIN suggestions s ON s.id=d.suggestion_id "
          "WHERE d.decided_by='auto' AND d.undone_at IS NULL AND s.status='accepted' ORDER BY d.at DESC",
        )
        .map((r) => r['suggestion_id'] as int),
  );

  (int, int) _many(Iterable<int> ids, bool Function(int) f) {
    var ok = 0, failed = 0;
    for (final id in ids.toList()) {
      try {
        if (f(id)) ok++;
      } on Exception {
        failed++;
      }
    }
    return (ok, failed);
  }

  void reject(int id) {
    cat.db.execute(
      "UPDATE suggestions SET status='rejected', decided_at=? WHERE id=?",
      [nowMs(), id],
    );
    if (cat.db.updatedRows == 0) {
      throw SuggestionException('suggestion not found');
    }
  }

  void reset(int id) => cat.db.execute(
    "UPDATE suggestions SET status='pending', decided_at=NULL WHERE id=?",
    [id],
  );

  bool _stillPending(int id) =>
      cat.db.select(
        "SELECT status='pending' AS p FROM suggestions WHERE id=?",
        [id],
      ).first['p'] ==
      1;

  int acceptBulk(double min, {String? source}) {
    var n = 0;
    for (final s in list(status: 'pending')) {
      if ((s.confidence ?? 0) < min || (source != null && s.source != source)) {
        continue;
      }
      if (!_stillPending(s.id)) continue;
      try {
        accept(s.id);
        n++;
      } on Exception {
        // a value the catalogue refuses is left pending
      }
    }
    return n;
  }

  /// Fills empty fields from the best suggestion at or above [minFill]; replaces an
  /// existing value only at or above [minReplace].
  /// Fields in [protect] are only filled, never replaced.
  int acceptRecommended(
    double minFill,
    double minReplace, {
    String by = 'you',
    Set<String> protect = const {},
  }) {
    var n = 0;
    for (final s in list(status: 'pending')) {
      if (!autoFields.contains(s.field)) continue;
      final empty = s.currentValue == null || s.currentValue!.trim().isEmpty;
      if (!empty && protect.contains(s.field)) continue;
      if ((s.confidence ?? 0) < (empty ? minFill : minReplace)) continue;
      if (!_stillPending(s.id)) continue;
      try {
        accept(s.id, by: by);
        n++;
      } on Exception {
        // left pending
      }
    }
    return n;
  }

  /// Offline suggestions: file names, folder genres, years in names and the most
  /// common spellings in the library. Returns how many were created.
  int generateLocal() {
    int count() =>
        cat.db.select('SELECT COUNT(*) AS n FROM suggestions').first['n']
            as int;
    final before = count();
    final rows = cat.db.select(
      'SELECT t.id, COALESCE(u.title, t.title) AS title, COALESCE(u.artist, t.artist) AS artist, '
      'COALESCE(u.musical_key, t.key_tag) AS cur_key, COALESCE(u.bpm, t.bpm_tag) AS cur_bpm, '
      'COALESCE(u.genre, t.genre) AS genre, COALESCE(u.year, t.year) AS year, t.file_name, t.rel_path '
      "FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.presence='present' AND t.read_status='ok'",
    );
    String artistKey(String a) =>
        fold(a.trim())
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty)
            .join(' ');
    String genreKey(String g) =>
        fold(g).runes
            .where((r) => _isAlnumRune(r))
            .map(String.fromCharCode)
            .join();
    final artistForms = <String, Map<String, int>>{},
        genreForms = <String, Map<String, int>>{};
    for (final r in rows) {
      final a = r['artist'] as String?, g = r['genre'] as String?;
      if (a != null) {
        final m = artistForms[artistKey(a)] ??= {};
        m[a.trim()] = (m[a.trim()] ?? 0) + 1;
      }
      if (g != null) {
        final m = genreForms[genreKey(g)] ??= {};
        m[g.trim()] = (m[g.trim()] ?? 0) + 1;
      }
    }
    // Most common form; ties go to the longer spelling (1.x max_by_key (count, len)).
    (String, int)? best(Map<String, int>? m) {
      if (m == null || m.isEmpty) return null;
      final e = m.entries.reduce((x, y) {
        if (y.value != x.value) return y.value > x.value ? y : x;
        if (y.key.length != x.key.length) {
          return y.key.length > x.key.length ? y : x;
        }
        return y; // max_by keeps the last of equal maxima
      });
      return (e.key, e.value);
    }

    for (final r in rows) {
      final id = r['id'] as int,
          file = r['file_name'] as String,
          rel = r['rel_path'] as String;
      final title = r['title'] as String?,
          artist = r['artist'] as String?,
          genre = r['genre'] as String?;
      final dot = file.lastIndexOf('.');
      final stem = dot > 0 ? file.substring(0, dot) : file;
      final named = parseFileName(stem);
      final parsed = named == null ? null : (named.artist, named.title);
      // BPM and key come from Serato's analysis, never from the name.
      if (parsed != null) {
        if (artist == null) {
          insertSuggestion(
            cat,
            id,
            'artist',
            null,
            parsed.$1,
            'File name',
            'Parsed from the file name "$file".',
            0.6,
          );
        }
        if (title == null) {
          insertSuggestion(
            cat,
            id,
            'title',
            null,
            parsed.$2,
            'File name',
            'Parsed from the file name "$file".',
            0.6,
          );
        }
      } else if (title == null) {
        insertSuggestion(
          cat,
          id,
          'title',
          null,
          _stripTrackNumber(stem).trim(),
          'File name',
          'Taken from the file name.',
          0.4,
        );
      }
      if (r['year'] == null) {
        final y = yearIn(file) ?? yearIn(rel);
        if (y != null) {
          insertSuggestion(
            cat,
            id,
            'year',
            null,
            '$y',
            'File name',
            'A year in brackets appears in the file or folder name.',
            0.45,
          );
        }
      }
      if (genre == null) {
        final folders = rel.split(RegExp(r'[/\\]'));
        for (final f in folders.reversed.skip(1)) {
          if (knownGenres.contains(fold(f.trim()))) {
            insertSuggestion(
              cat,
              id,
              'genre',
              null,
              f.trim(),
              'Folder name',
              'The file is in a folder called "${f.trim()}".',
              0.4,
            );
            break;
          }
        }
      }
      if (artist != null) {
        final b = best(artistForms[artistKey(artist)]);
        if (b != null && b.$1 != artist.trim() && b.$2 >= 2) {
          insertSuggestion(
            cat,
            id,
            'artist',
            artist,
            b.$1,
            'Library consistency',
            '"${b.$1}" is how this artist is written on ${b.$2} other tracks.',
            0.55,
          );
        }
      }
      if (genre != null) {
        final b = best(genreForms[genreKey(genre)]);
        if (b != null && b.$1 != genre.trim() && b.$2 >= 2) {
          insertSuggestion(
            cat,
            id,
            'genre',
            genre,
            b.$1,
            'Library consistency',
            '"${b.$1}" is the spelling used on ${b.$2} other tracks.',
            0.5,
          );
        }
      }
    }
    final after = count();
    return after > before ? after - before : 0;
  }
}

final _alnumRe = RegExp(r'[\p{L}\p{N}]', unicode: true);
bool _isAlnumRune(int r) => _alnumRe.hasMatch(String.fromCharCode(r));
