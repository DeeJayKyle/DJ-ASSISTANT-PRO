import '../../core/catalogue.dart';
import '../../core/crates.dart';
import '../../core/embeddings.dart';
import '../../core/text.dart';
import 'gemini_cloud_service.dart';
import 'online_metadata_service.dart';

/// One line of an external tracklist (Spotify, YouTube, CSV or pasted).
class TracklistLine {
  const TracklistLine(this.artist, this.title);
  final String artist, title;
}

/// Where a tracklist line landed in the library.
class DiscoveryMatch {
  const DiscoveryMatch(this.line, this.trackId, this.confidence, this.via);
  final TracklistLine line;
  final int? trackId;

  /// 0–100.
  final int confidence;

  /// 'exact', 'gemini' or 'none'.
  final String via;
}

final _noise = RegExp(
  r'\s*[\(\[](official( music)? video|official audio|lyrics?( video)?|audio|visualizer|hd|hq|4k)[\)\]]',
  caseSensitive: false,
);

List<String> _csvRow(String line) {
  final out = <String>[];
  final b = StringBuffer();
  var q = false;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (q) {
      if (c == '"' && i + 1 < line.length && line[i + 1] == '"') {
        b.write('"');
        i++;
      } else if (c == '"') {
        q = false;
      } else {
        b.write(c);
      }
    } else if (c == '"') {
      q = true;
    } else if (c == ',') {
      out.add(b.toString().trim());
      b.clear();
    } else {
      b.write(c);
    }
  }
  out.add(b.toString().trim());
  return out;
}

/// Reads a tracklist: a CSV with artist and title columns (Spotify exports
/// use "Track Name" and "Artist Name(s)"), or one "Artist - Title" per line
/// (YouTube playlist titles, with "(Official Video)" and the like removed).
/// Numbering ("01.", "1)") and blank lines are skipped.
List<TracklistLine> parseTracklist(String text) {
  final lines = text
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty) return const [];
  final head = _csvRow(lines.first).map((h) => h.toLowerCase()).toList();
  final ai = head.indexWhere((h) => h.startsWith('artist'));
  final ti = head.indexWhere(
    (h) => h == 'title' || h == 'track name' || h == 'track' || h == 'name',
  );
  if (ai >= 0 && ti >= 0) {
    return [
      for (final l in lines.skip(1))
        if (_csvRow(l) case final r when r.length > ai && r.length > ti)
          if (r[ai].isNotEmpty && r[ti].isNotEmpty)
            TracklistLine(r[ai].split(RegExp(r'[,;]')).first.trim(), r[ti]),
    ];
  }
  final out = <TracklistLine>[];
  for (var l in lines) {
    l = l.replaceFirst(RegExp(r'^\d{1,3}[\.\)]\s*'), '');
    l = l.replaceAll(_noise, '').trim();
    final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(l);
    if (m != null) {
      out.add(TracklistLine(m.group(1)!.trim(), m.group(2)!.trim()));
    }
  }
  return out;
}

/// Library tracks that might be [line]: same base title, or same words.
List<(int, String, bool)> localCandidates(
  Catalogue cat,
  TracklistLine line, {
  int limit = 6,
}) {
  final wantT = baseTitle(line.title), wantA = baseArtist(line.artist);
  final words = fold('${line.artist} ${line.title}')
      .split(RegExp(r'\s+'))
      .where((w) => w.length > 2)
      .take(4)
      .toList();
  if (words.isEmpty) return const [];
  final rows = cat.db.select(
    'SELECT t.id, COALESCE(u.artist, t.artist) AS artist, COALESCE(u.title, t.title) AS title, '
    'COALESCE(u.version_label, t.version_hint) AS version, t.duration_ms, '
    'COALESCE(u.bpm, t.bpm_tag) AS bpm FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
    "WHERE t.presence='present' AND ${[for (final _ in words) "t.search_text LIKE ? ESCAPE '\\'"].join(' AND ')} "
    'LIMIT 50',
    [for (final w in words) '%${likeEscape(w)}%'],
  );
  final out = <(int, String, bool)>[];
  for (final r in rows) {
    final a = '${r['artist'] ?? ''}', t = '${r['title'] ?? ''}';
    final exact = baseTitle(t) == wantT && baseArtist(a) == wantA;
    final desc = [
      '$a – $t',
      if (r['version'] != null) '(${r['version']})',
      if (r['bpm'] != null) '· ${(r['bpm'] as num).round()} BPM',
      if (r['duration_ms'] != null)
        '· ${((r['duration_ms'] as int) / 1000).round()} s',
    ].join(' ');
    out.add((r['id'] as int, desc, exact));
  }
  out.sort((x, y) => (y.$3 ? 1 : 0).compareTo(x.$3 ? 1 : 0));
  return out.take(limit).toList();
}

/// Matches an external tracklist to the library. A single exact match is
/// taken as is; the rest are checked by Gemini in batches (when it is on),
/// which tells versions apart and catches spelling differences.
Future<List<DiscoveryMatch>> matchTracklist(
  Catalogue cat,
  List<TracklistLine> lines, {
  GeminiCloud? gemini,
  int batch = 30,
}) async {
  final out = List<DiscoveryMatch?>.filled(lines.length, null);
  final ask = <int>[];
  final cands = <int, List<(int, String, bool)>>{};
  for (final (i, l) in lines.indexed) {
    final c = localCandidates(cat, l);
    cands[i] = c;
    final exact = c.where((x) => x.$3).toList();
    if (exact.length == 1) {
      out[i] = DiscoveryMatch(l, exact.first.$1, 95, 'exact');
    } else if (c.isEmpty) {
      out[i] = DiscoveryMatch(l, null, 0, 'none');
    } else {
      ask.add(i);
    }
  }
  if (gemini != null) {
    for (var s = 0; s < ask.length; s += batch) {
      final part = ask.sublist(s, (s + batch).clamp(0, ask.length));
      final res = await gemini.verifyMatches([
        for (final i in part)
          MatchQuestion(lines[i].artist, lines[i].title, [
            for (final c in cands[i]!) (c.$1, c.$2),
          ]),
      ]);
      for (final (k, i) in part.indexed) {
        final (id, conf) = res[k];
        out[i] = DiscoveryMatch(
          lines[i],
          id,
          conf,
          id == null ? 'none' : 'gemini',
        );
      }
    }
  }
  return [
    for (final (i, m) in out.indexed)
      m ??
          (cands[i]!.isNotEmpty && cands[i]!.first.$3
              ? DiscoveryMatch(lines[i], cands[i]!.first.$1, 60, 'exact')
              : DiscoveryMatch(lines[i], null, 0, 'none')),
  ];
}

/// Track ids in a crate (manual or smart).
List<int> crateMemberIds(Catalogue cat, int crateId) {
  final (sql, params) = CratesService(cat).membership(crateId);
  return [
    for (final r in cat.db.select(
      'SELECT t.id FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
      'LEFT JOIN analysis a ON a.track_id=t.id '
      'LEFT JOIN library_roots r ON r.id=t.root_id '
      "WHERE t.presence='present' AND ($sql)",
      params,
    ))
      r['id'] as int,
  ];
}

/// "Tracks that fit this crate": library tracks that sound most like the
/// crate, from the Gemini Embedding vectors.
List<(int, double)> tracksThatFit(
  Catalogue cat,
  int crateId, {
  int limit = 25,
}) => EmbeddingStore(cat).fitsCrate(crateMemberIds(cat, crateId), limit: limit);

/// A Discovery search from a seed track: sound-alikes in the library (by
/// vector) and Last.fm's similar tracks, marked when the DJ already has
/// them.
Future<List<(String, String, int?, double, String)>> similarTo(
  Catalogue cat,
  int seedId, {
  OnlineMetadataService? lastfm,
  int limit = 25,
}) async {
  final out = <(String, String, int?, double, String)>[];
  final vs = EmbeddingStore(cat).all();
  final ranked = rankByCentroid(vs, [seedId], limit: limit);
  String at(int id, String col) =>
      '${cat.db.select('SELECT COALESCE(u.$col, t.$col) AS v FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?', [id]).firstOrNull?['v'] ?? ''}';
  for (final (id, sim) in ranked) {
    out.add((at(id, 'artist'), at(id, 'title'), id, sim, 'Sounds alike'));
  }
  if (lastfm != null) {
    final a = at(seedId, 'artist'), t = at(seedId, 'title');
    for (final (sa, st, match) in await lastfm.similar(a, t)) {
      final have = localCandidates(
        cat,
        TracklistLine(sa, st),
      ).where((c) => c.$3).firstOrNull?.$1;
      out.add((sa, st, have, match, 'Last.fm'));
    }
  }
  return out;
}
