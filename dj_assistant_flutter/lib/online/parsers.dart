/// JSON parsers for the online services (1.x `dj-online` parsers), kept apart
/// from the network code so they can be tested on sample replies.
library;

import '../core/keys.dart';
import 'online.dart';

Object? at(Object? v, String path) {
  Object? cur = v;
  for (final p in path.split('/').where((s) => s.isNotEmpty)) {
    if (cur is Map) {
      cur = cur[p];
    } else if (cur is List) {
      final i = int.tryParse(p);
      cur = (i != null && i >= 0 && i < cur.length) ? cur[i] : null;
    } else {
      return null;
    }
  }
  return cur;
}

String? str(Object? v) => v is String ? v : null;
int? integer(Object? v) => v is int
    ? v
    : (v is double && v == v.truncateToDouble() ? v.toInt() : null);
double? number(Object? v) => v is num ? v.toDouble() : null;
List<Object?> list(Object? v) => v is List ? v : const [];

/// Lucene phrase: escape backslash and double quote.
String luceneQuote(String s) =>
    '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

/// "afro house" -> "Afro House".
String titleCase(String g) => g
    .split(' ')
    .map((w) => w.isEmpty ? '' : w[0].toUpperCase() + w.substring(1))
    .join(' ');

String _credit(Map r) =>
    list(r['artist-credit'])
        .whereType<Map>()
        .map((c) => '${str(c['name']) ?? ''}${str(c['joinphrase']) ?? ''}')
        .join();

CatalogMatch? parseDeezer(Object? track, Object? album) {
  final title = str(at(track, 'title'));
  final artist = str(at(track, 'artist/name'));
  if (title == null || artist == null) return null;
  String? text(Object? v) {
    final s = str(v);
    return (s == null || s.trim().isEmpty || s == '0000-00-00') ? null : s;
  }

  final dur = integer(at(track, 'duration'));
  final bpm = number(at(track, 'bpm'));
  return CatalogMatch(
    source: 'Deezer',
    title: title,
    artist: artist,
    album: text(at(track, 'album/title')),
    durationMs: (dur != null && dur > 0) ? dur * 1000 : null,
    bpm: (bpm != null && bpm > 0) ? bpm : null,
    releaseDate:
        text(at(track, 'release_date')) ?? text(at(album, 'release_date')),
    genres: [
      for (final g in list(at(album, 'genres/data'))) ?str(at(g, 'name')),
    ],
    label: text(at(album, 'label')),
    isrc: text(at(track, 'isrc')),
    artworkUrl:
        text(at(track, 'album/cover_xl')) ?? text(at(album, 'cover_xl')),
  );
}

/// Albums that are DJ mixes, festival sets or compilations: their name is
/// not the track's album (CrateMate's list, MIT).
bool isCompilationAlbum(String album) {
  final a = album.toLowerCase();
  return const [
    'dj mix',
    '(mixed)',
    'top 100',
    'open air',
    'festival',
    ' various',
    'compilation',
    'best of ',
    'hits 20',
  ].any(a.contains);
}

/// iTunes Search API results (`results[]`), cover enlarged to 600 px.
List<CatalogMatch> parseItunes(Object? v) => [
  for (final r in list(at(v, 'results')))
    if ((str(at(r, 'trackName')), str(at(r, 'artistName'))) case (
      final t?,
      final a?,
    ))
      CatalogMatch(
        source: 'iTunes',
        title: t,
        artist: a,
        album: switch (str(at(r, 'collectionName'))) {
          final c? when !isCompilationAlbum(c) => c,
          _ => null,
        },
        durationMs: integer(at(r, 'trackTimeMillis')),
        releaseDate: str(at(r, 'releaseDate')),
        genres: [?str(at(r, 'primaryGenreName'))],
        artworkUrl: str(at(r, 'artworkUrl100'))
            ?.replaceFirst(RegExp(r'\d+x\d+bb'), '600x600bb'),
      ),
];

/// Discogs database search results (releases). Their title is
/// "Artist - Release"; styles come before the broad genres.
List<CatalogMatch> parseDiscogs(Object? v, String artist, String title) => [
  for (final r in list(at(v, 'results')))
    if (str(at(r, 'title')) case final rt?)
      () {
        final i = rt.indexOf(' - ');
        final relArtist = i > 0 ? rt.substring(0, i) : artist;
        final release = i > 0 ? rt.substring(i + 3) : rt;
        final cover = str(at(r, 'cover_image'));
        return CatalogMatch(
          source: 'Discogs',
          title: title,
          artist: relArtist.replaceFirst(RegExp(r'\s*\(\d+\)$'), ''),
          album: isCompilationAlbum(release) ? null : release,
          releaseDate: str(at(r, 'year')) ?? '${integer(at(r, 'year')) ?? ''}',
          label: str(list(at(r, 'label')).firstOrNull),
          genres: [
            for (final g in list(at(r, 'style'))) ?str(g),
            for (final g in list(at(r, 'genre')))
              if (str(g) case final x? when x != 'Electronic') x,
          ],
          artworkUrl: cover == null || cover.contains('spacer.gif')
              ? null
              : cover,
        );
      }(),
];

List<MbRecording> parseMbRecordings(Object? v) => [
  for (final r in list(at(v, 'recordings')).whereType<Map>())
    () {
      final tags = <(int, String)>[
        for (final t in list(r['tags']))
          if (str(at(t, 'name')) case final n?)
            (integer(at(t, 'count')) ?? 0, n),
      ];
      // stable sort by count, highest first (Rust sort_by_key is stable)
      final idx = List.generate(tags.length, (i) => i)
        ..sort((a, b) {
          final c = tags[b].$1.compareTo(tags[a].$1);
          return c != 0 ? c : a.compareTo(b);
        });
      final rels = list(r['releases']);
      Object? rel;
      for (final x in rels) {
        final d = at(x, 'date');
        if (d is! String) continue;
        if (rel == null || d.compareTo(str(at(rel, 'date')) ?? '9999') < 0) {
          rel = x;
        }
      }
      rel ??= rels.isEmpty ? null : rels.first;
      final first = str(r['first-release-date']);
      final dis = str(r['disambiguation']);
      return MbRecording(
        mbid: str(r['id']) ?? '',
        title: str(r['title']) ?? '',
        artist: _credit(r),
        score: number(r['score']) ?? 0,
        firstReleaseDate: (first == null || first.isEmpty) ? null : first,
        releaseTitle: str(at(rel, 'title')),
        tags: [for (final i in idx.take(5)) tags[i].$2],
        isrcs: [for (final i in list(r['isrcs'])) ?str(i)],
        lengthMs: integer(r['length']),
        disambiguation: (dis == null || dis.isEmpty) ? null : dis,
      );
    }(),
];

/// A key in any notation as Camelot, when it is a real key.
String? camelotOf(String k) {
  final c = normalizeKey(k);
  return (c != null && parseCamelot(c) != null) ? c : null;
}

/// GetSongBPM search (`type=both`): tempo and key of each song found.
List<CatalogMatch> parseGetSongBpm(Object? v) => [
  for (final r in list(at(v, 'search')))
    if (str(at(r, 'title')) case final t?)
      CatalogMatch(
        source: 'GetSongBPM',
        title: t,
        artist: str(at(r, 'artist/name')) ?? str(at(r, 'artist/0/name')) ?? '',
        album: str(at(r, 'album/title')),
        releaseDate: switch (at(r, 'album/year')) {
          final int y => '$y',
          final String y when y.isNotEmpty => y,
          _ => null,
        },
        bpm: switch (number(at(r, 'tempo')) ??
            double.tryParse(str(at(r, 'tempo')) ?? '')) {
          final b? when b > 0 => b,
          _ => null,
        },
        key: str(at(r, 'camelot')) ?? str(at(r, 'key_of')),
      ),
];

/// Last.fm `track.getInfo`: community tags (genre and mood), album and
/// length. Tags are ordered by how many listeners used them.
CatalogMatch? parseLastFmTrack(Object? v) {
  final t = at(v, 'track');
  final title = str(at(t, 'name'));
  final artist = str(at(t, 'artist/name'));
  if (title == null || artist == null) return null;
  final dur =
      integer(at(t, 'duration')) ?? int.tryParse(str(at(t, 'duration')) ?? '');
  return CatalogMatch(
    source: 'Last.fm',
    title: title,
    artist: artist,
    album: str(at(t, 'album/title')),
    durationMs: dur != null && dur > 0 ? dur : null,
    genres: [
      for (final g in list(at(t, 'toptags/tag')))
        if (str(at(g, 'name')) case final n? when n.trim().isNotEmpty)
          titleCase(n.trim().toLowerCase()),
    ].take(8).toList(),
  );
}

/// Last.fm `track.getSimilar`: (artist, title, match 0–1).
List<(String, String, double)> parseLastFmSimilar(Object? v) => [
  for (final t in list(at(v, 'similartracks/track')))
    if ((str(at(t, 'artist/name')), str(at(t, 'name'))) case (
      final a?,
      final n?,
    ))
      (
        a,
        n,
        number(at(t, 'match')) ??
            double.tryParse(str(at(t, 'match')) ?? '') ??
            0,
      ),
];
