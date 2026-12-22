import 'dart:async';
import 'dart:convert';

import '../../core/catalogue.dart';
import '../../core/genres.dart';
import '../../core/settings.dart';
import '../../core/text.dart';
import '../../online/online.dart';
import '../../online/youtube_music.dart';
import 'tag_match.dart';
import 'throughput.dart' show runPool;

/// A place genre, year, artist and title come from.
class TagSource {
  const TagSource(this.id, this.name, this.width, {this.key});

  /// Also the service id its switch is saved under.
  final String id;
  final String name;

  /// Requests at once. YouTube gets one at a time; Google Search several.
  final int width;

  /// The saved API key it needs, if any.
  final String? key;
}

const googleSource = TagSource(
  'google_search',
  'Google Search',
  4,
  key: 'gemini',
);
const ytMusicSource = TagSource('ytmusic', 'YouTube Music', 1);
const ytVideoSource = TagSource('ytvideos', 'YouTube', 1);

/// Every tag source. All that are switched on are asked at the same time;
/// this order only settles answers that arrive together.
const tagSources = [googleSource, ytMusicSource, ytVideoSource];

/// Tracks raced at once: as many as Google Search takes, so its answers are
/// being fetched ahead while YouTube works through the same tracks.
const raceWidth = 4;

/// One source's match for a track.
class SourceMatch {
  const SourceMatch({
    required this.source,
    required this.title,
    required this.artist,
    required this.confidence,
    this.genre,
    this.year,
    this.album,
    this.artworkUrl,
    this.trusted = true,
    this.artistGenre = false,
  });
  final String source, title, artist;

  /// 0–1: how surely this is the same song.
  final double confidence;
  final String? genre, album, artworkUrl;
  final int? year;

  /// May its artist and title correct the DJ's?
  final bool trusted;

  /// The genre is the artist's usual one, so it only fills an empty genre.
  final bool artistGenre;

  bool get complete => genre != null && year != null;

  Map<String, Object?> toJson() => {
    'source': source,
    'title': title,
    'artist': artist,
    'confidence': confidence,
    'genre': ?genre,
    'year': ?year,
    'album': ?album,
    'artwork_url': ?artworkUrl,
    if (!trusted) 'trusted': false,
    if (artistGenre) 'artist_genre': true,
  };

  static SourceMatch? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = j['source'], t = j['title'], a = j['artist'];
    final c = j['confidence'];
    if (s is! String || t is! String || a is! String || c is! num) return null;
    return SourceMatch(
      source: s,
      title: t,
      artist: a,
      confidence: c.toDouble(),
      genre: j['genre'] as String?,
      year: (j['year'] as num?)?.toInt(),
      album: j['album'] as String?,
      artworkUrl: j['artwork_url'] as String?,
      trusted: j['trusted'] != false,
      artistGenre: j['artist_genre'] == true,
    );
  }
}

/// What the race found for a track: the winner's values, gaps filled from
/// answers that had also arrived, and which source gave each.
class RaceResult {
  const RaceResult({
    this.winner,
    this.values = const {},
    this.from = const {},
    this.confidence = 0,
    this.artworkUrl,
    this.fillOnly = const {},
    this.asked = 0,
    this.failed = 0,
    this.retryLater = false,
  });
  final String? winner;

  /// Suggestion fields: genre, year, and artist, title, album where they
  /// may be changed.
  final Map<String, String> values;

  /// Field → source name.
  final Map<String, String> from;
  final double confidence;
  final String? artworkUrl;

  /// Fields that may fill an empty tag but not replace one.
  final Set<String> fillOnly;

  /// Google could not be asked (quota, offline) about a tag still missing:
  /// the track must be looked up again on the next run.
  final bool retryLater;

  /// Sources asked, and how many of them could not answer (offline, over
  /// quota). When all failed the track has not really been looked up.
  final int asked, failed;

  bool get lookedUp => asked > failed && !retryLater;
}

/// How one source did.
class SourceStats {
  int asked = 0, answered = 0, matched = 0, won = 0, cached = 0;
  int milliseconds = 0;

  double? get averageSeconds =>
      answered == 0 ? null : milliseconds / answered / 1000;

  Map<String, Object?> toJson() => {
    'asked': asked,
    'answered': answered,
    'matched': matched,
    'won': won,
    'cached': cached,
    'ms': milliseconds,
  };

  void add(Map<Object?, Object?> j) {
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    asked += n('asked');
    answered += n('answered');
    matched += n('matched');
    won += n('won');
    cached += n('cached');
    milliseconds += n('ms');
  }
}

/// The setting holding every run's statistics added up.
const _totalsSetting = 'tag_source_stats';

/// All-time statistics per source id.
Map<String, SourceStats> tagSourceTotals(Catalogue cat) {
  final out = {for (final s in tagSources) s.id: SourceStats()};
  try {
    final j = jsonDecode(cat.getSetting(_totalsSetting) ?? '{}');
    if (j is Map) {
      for (final s in tagSources) {
        if (j[s.id] case final Map<Object?, Object?> m) out[s.id]!.add(m);
      }
    }
  } on FormatException {
    // damaged statistics start again from nothing
  }
  return out;
}

/// Answers by source and song, kept in the catalogue: a re-run and every
/// copy of a song ask nobody again. A match stands for 120 days, "nothing
/// found" for a week.
class SourceCache {
  SourceCache(this.cat);
  final Catalogue cat;
  static const _hit = Duration(days: 120), _miss = Duration(days: 7);

  static String songKey(String artist, String title) =>
      '${baseArtist(artist)}|${baseTitle(title)}';

  /// (known, match): known with a null match means "asked, nothing found".
  (bool, SourceMatch?) get(String source, String artist, String title) {
    final r = cat.db.select(
      'SELECT candidates_json, fetched_at FROM metadata_lookup_cache '
      'WHERE lookup_key=? AND providers=?',
      ['$source|${songKey(artist, title)}', source],
    );
    if (r.isEmpty) return (false, null);
    final age = nowMs() - (r.first['fetched_at'] as int);
    try {
      final j = jsonDecode(r.first['candidates_json'] as String) as List;
      final m = j.isEmpty ? null : SourceMatch.fromJson(j.first);
      final max = m == null ? _miss : _hit;
      return age > max.inMilliseconds ? (false, null) : (true, m);
    } on Object {
      return (false, null);
    }
  }

  void put(String source, String artist, String title, SourceMatch? m) =>
      cat.db.execute(
        'INSERT OR REPLACE INTO metadata_lookup_cache '
        '(lookup_key, providers, candidates_json, fetched_at) VALUES (?,?,?,?)',
        [
          '$source|${songKey(artist, title)}',
          source,
          jsonEncode([?m?.toJson()]),
          nowMs(),
        ],
      );
}

/// Requests to one source, [width] at a time; one that has not started can
/// be dropped.
class _Lane {
  _Lane(this.width);
  final int width;
  var _running = 0;
  final _waiting = <_Ticket>[];

  Future<T?> run<T>(_Ticket t, Future<T> Function() f) async {
    if (_running >= width) {
      t.queued = true;
      _waiting.add(t);
      if (!await t._turn.future) return null;
    } else {
      _running++;
    }
    t.started = true;
    try {
      return await f();
    } finally {
      _running--;
      while (_waiting.isNotEmpty) {
        final next = _waiting.removeAt(0);
        if (next.dropped) continue;
        _running++;
        next._turn.complete(true);
        break;
      }
    }
  }
}

class _Ticket {
  final _turn = Completer<bool>();
  var queued = false, started = false, dropped = false;

  /// True when the request had not started and now never will.
  bool drop() {
    if (!queued || started || dropped || _turn.isCompleted) return false;
    dropped = true;
    _turn.complete(false);
    return true;
  }
}

/// Asks every switched-on source about a track at the same time. The first
/// to answer with both a genre and a year tags it; the others are not
/// waited for and move on to the next track. Ported from CrateMate (MIT).
class TagRace {
  TagRace(
    this.online, {
    required List<TagSource> sources,
    String? Function(String key)? secret,
    this.cache,
  }) : sources = [
         for (final s in tagSources)
           if (sources.contains(s)) s,
       ],
       _secret = secret ?? ((_) => null);

  /// The sources switched on in [cat] whose key (if any) is saved.
  factory TagRace.forCatalogue(Catalogue cat, Online online, Secrets secrets) =>
      TagRace(
        online,
        sources: activeSources(cat, secrets),
        secret: secrets.get,
        cache: SourceCache(cat),
      );

  static List<TagSource> activeSources(Catalogue cat, Secrets secrets) => [
    for (final s in tagSources)
      if (serviceEnabled(cat, s.id) &&
          (s.key == null || secrets.get(s.key!) != null))
        s,
  ];

  final Online online;
  final List<TagSource> sources;
  final String? Function(String) _secret;
  final SourceCache? cache;

  /// This run's statistics, by source id.
  late final stats = {for (final s in sources) s.id: SourceStats()};
  late final _lanes = {for (final s in sources) s.id: _Lane(s.width)};

  /// Sources given up on for this run, and why.
  final stopped = <String, String>{};
  final _failures = <String, int>{};
  var _closed = false;

  bool get isEmpty => sources.isEmpty;

  /// Races [artist] – [title]. With [wantAlbum], YouTube Music is waited
  /// (or Google) is waited for even when another source won, for the album.
  ///
  /// Whatever is still missing after the race is forced: Google searches
  /// again, more thoroughly, with the [fileName] to go by too.
  Future<RaceResult> lookup(
    String artist,
    String title, {
    bool wantAlbum = false,
    String fileName = '',
  }) async {
    if (title.trim().isEmpty || sources.isEmpty) return const RaceResult();
    final arrived = <SourceMatch>[];
    final tickets = <String, _Ticket>{};
    final open = <String>{for (final s in sources) s.id};
    var asked = 0, failed = 0;
    SourceMatch? winner;
    final done = Completer<void>();
    void check() {
      if (done.isCompleted) return;
      final albumPending =
          wantAlbum &&
          (open.contains(ytMusicSource.id) || open.contains(googleSource.id)) &&
          !arrived.any((m) => m.album != null);
      if (open.isEmpty || (winner != null && !albumPending)) done.complete();
    }

    for (final s in sources) {
      final t = tickets[s.id] = _Ticket();
      asked++;
      unawaited(
        _ask(s, t, artist, title).then((answer) {
          final (ok, m) = answer;
          open.remove(s.id);
          if (!ok) failed++;
          if (m != null && !done.isCompleted) {
            arrived.add(m);
            if (winner == null && m.complete) winner = m;
          }
          check();
        }),
      );
    }
    await done.future;
    // requests that have not started are dropped; running ones finish into
    // the cache
    for (final s in sources) {
      if (!open.contains(s.id)) continue;
      if (tickets[s.id]!.drop()) stats[s.id]!.asked--;
    }
    bool missing(Object? Function(SourceMatch) f) =>
        !arrived.any((m) => f(m) != null);
    var retryLater = false;
    if (sources.contains(googleSource) &&
        (missing((m) => m.genre) ||
            missing((m) => m.year) ||
            (wantAlbum && missing((m) => m.album)))) {
      final (ok, m) = await _ask(
        googleSource,
        _Ticket(),
        artist,
        title,
        fileName: fileName,
      );
      retryLater = !ok;
      if (m != null) arrived.add(m);
    }
    final w =
        winner ??
        arrived.where((m) => m.genre != null || m.year != null).firstOrNull ??
        arrived.firstOrNull;
    if (w == null) {
      return RaceResult(asked: asked, failed: failed, retryLater: retryLater);
    }
    stats[w.source]!.won++;
    return _merge(w, arrived, artist, title, asked, failed, retryLater);
  }

  static RaceResult _merge(
    SourceMatch w,
    List<SourceMatch> arrived,
    String artist,
    String title,
    int asked,
    int failed,
    bool retryLater,
  ) {
    final order = [w, ...arrived.where((m) => !identical(m, w))];
    final values = <String, String>{}, from = <String, String>{};
    void take(String field, String? Function(SourceMatch) f) {
      for (final m in order) {
        final v = f(m);
        if (v != null && v.isNotEmpty) {
          values[field] = v;
          from[field] = sourceName(m.source);
          return;
        }
      }
    }

    take('genre', (m) => m.artistGenre ? null : m.genre);
    final fillOnly = <String>{};
    if (!values.containsKey('genre')) {
      take('genre', (m) => m.genre);
      if (values.containsKey('genre')) fillOnly.add('genre');
    }
    take('year', (m) => m.year?.toString());
    take('album', (m) => m.album);
    take(
      'artist',
      (m) => m.trusted ? correctedArtist(artist, m.artist, m.confidence) : null,
    );
    take(
      'title',
      (m) => m.trusted ? correctedTitle(title, m.title, m.confidence) : null,
    );
    return RaceResult(
      winner: sourceName(w.source),
      values: values,
      from: from,
      confidence: w.confidence,
      artworkUrl: order.map((m) => m.artworkUrl).nonNulls.firstOrNull,
      fillOnly: fillOnly,
      asked: asked,
      failed: failed,
      retryLater: retryLater,
    );
  }

  /// (answered, match). A failed source gives (false, null).
  Future<(bool, SourceMatch?)> _ask(
    TagSource s,
    _Ticket ticket,
    String artist,
    String title, {
    String? fileName,
  }) async {
    final cached = fileName == null ? s.id : '${s.id}_deep';
    final st = stats[s.id]!;
    if (cache?.get(cached, artist, title) case (true, final m)) {
      st.cached++;
      return (true, m);
    }
    if (stopped.containsKey(s.id)) return (false, null);
    st.asked++;
    try {
      final r = await _lanes[s.id]!.run(ticket, () async {
        if (stopped.containsKey(s.id) || _closed) return (false, null);
        // another copy of the song may have been answered while waiting
        if (cache?.get(cached, artist, title) case (true, final m)) {
          return (true, m);
        }
        final sw = Stopwatch()..start();
        final m = fileName == null
            ? await _find(s, artist, title)
            : await _force(artist, title, fileName);
        _failures[s.id] = 0;
        if (!_closed) {
          st
            ..answered += 1
            ..matched += m == null ? 0 : 1
            ..milliseconds += sw.elapsedMilliseconds;
          cache?.put(cached, artist, title, m);
        }
        return (true, m);
      });
      return r ?? (false, null);
    } on SourceDownException catch (e) {
      // over quota or refused: every later track would fail too
      stopped.putIfAbsent(s.id, () => e.message);
      return (false, null);
    } on OnlineException catch (e) {
      // this track is asked again next run; a source that keeps failing
      // (offline, say) is given up on
      final n = _failures[s.id] = (_failures[s.id] ?? 0) + 1;
      if (n >= 3) stopped.putIfAbsent(s.id, () => e.message);
      return (false, null);
    } on Object {
      return (false, null); // this track only; not cached, so asked again
    }
  }

  Future<SourceMatch?> _find(TagSource s, String artist, String title) async {
    final by = searchArtist(artist);
    final (bare, _) = splitTitle(title);
    final asked = bare.isEmpty ? title : bare;
    Future<List<SourceRecord>> query(String t) => switch (s.id) {
      'google_search' => _google(by, t),
      'ytmusic' => _songs(by, t),
      _ => _videos(by, t),
    };
    var (best, sure) = bestMatch(await query(asked), by, asked);
    if (best == null && asked.contains(' - ')) {
      // "Artist - Album - Title" names leave "Album - Title" as the title
      final last = asked.split(' - ').last.trim();
      (best, sure) = bestMatch(await query(last), by, last);
    }
    if (best == null) return null;
    var genre = best.genre, year = best.year;
    if (s.id == ytMusicSource.id && year == null && best.albumId != null) {
      year = await _quiet(() => online.ytmusicAlbumYear(best!.albumId!));
    } else if (s.id == ytVideoSource.id) {
      (genre, year) = await _videoDetails(best);
    }
    return SourceMatch(
      source: s.id,
      title: best.title,
      artist: best.artist,
      confidence: sure,
      genre: canonicalGenre(genre),
      year: year,
      album: isCompilation(best.album) ? null : best.album,
      artworkUrl: best.artworkUrl,
      trusted: !best.untrusted && !isCompilation(best.album),
    );
  }

  /// A detail that may be missing: its failure never fails the lookup.
  static Future<T?> _quiet<T>(Future<T?> Function() f) async {
    try {
      return await f();
    } on Object {
      return null;
    }
  }

  Future<List<SourceRecord>> _google(String artist, String title) async {
    final r = await online.googleTrack(
      _secret(googleSource.key!) ?? '',
      artist,
      title,
    );
    return [
      if (r != null)
        SourceRecord(
          title: r.title,
          artist: r.artist,
          genre: r.genre,
          year: r.year,
          album: r.album,
        ),
    ];
  }

  /// The thorough Google search. Its answer must still be this song: close
  /// to the tags, or with its artist and title both in the file name.
  Future<SourceMatch?> _force(
    String artist,
    String title,
    String fileName,
  ) async {
    final by = searchArtist(artist);
    final r = await online.googleTrack(
      _secret(googleSource.key!) ?? '',
      by,
      title,
      fileName: fileName,
    );
    if (r == null) return null;
    final (bare, _) = splitTitle(title);
    var (_, sure) = bestMatch(
      [SourceRecord(title: r.title, artist: r.artist)],
      by,
      bare.isEmpty ? title : bare,
    );
    if (sure == 0) {
      final name = _sameKey(fileName);
      final a = _sameKey(r.artist), t = _sameKey(r.title);
      if (a.length < 2 || t.length < 2) return null;
      if (!name.contains(a) || !name.contains(t)) return null;
      sure = matchAt;
    }
    return SourceMatch(
      source: googleSource.id,
      title: r.title,
      artist: r.artist,
      confidence: sure,
      genre: canonicalGenre(r.genre),
      year: r.year,
      album: isCompilation(r.album) ? null : r.album,
      artistGenre: r.artistGenre,
    );
  }

  Future<List<SourceRecord>> _songs(String artist, String title) async => [
    for (final i in await online.ytmusicSongs('$artist $title'.trim()))
      SourceRecord(
        title: i.title,
        artist: i.artists.join(', '),
        album: i.album,
        albumId: i.albumId,
        year: i.year,
        artworkUrl: i.artworkUrl,
      ),
  ];

  static final _titleJunk = RegExp(
    r'\s*[(\[][^)\]]*\b(?:official|video|audio|lyrics?|visuali[sz]er|hd|hq|4k|'
    r'premiere|out now|free download|full)\b[^)\]]*[)\]]',
    caseSensitive: false,
  );
  static String _sameKey(String s) =>
      fold(s)
          .replaceAll(RegExp(r'\s*[(\[][^)\]]*[)\]]'), ' ')
          .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  /// Official videos and art tracks, and uploads titled "Artist - Title"
  /// (whose tags carry genre words).
  Future<List<SourceRecord>> _videos(String artist, String title) async {
    final found = <(YtItem, String, String)>[];
    for (final i in await online.ytmusicVideos('$artist $title'.trim())) {
      if (i.videoId == null) continue;
      final name = i.title.replaceAll(_titleJunk, '').trim();
      final dash = name.indexOf(' - ');
      if (dash > 0) {
        found.add((
          i,
          name.substring(0, dash).trim(),
          name.substring(dash + 3).trim(),
        ));
      } else if (i.official) {
        found.add((i, i.artists.join(', '), name));
      } // else: an upload that doesn't say which track it is
    }
    return [
      for (final (i, a, t) in found)
        SourceRecord(
          title: t,
          artist: a,
          videoId: i.videoId,
          official: i.official,
          untrusted: !i.official,
          artworkUrl: i.artTrack ? i.artworkUrl : null,
          peerIds: [
            for (final (o, _, ot) in found)
              if (!identical(o, i) && _sameKey(ot) == _sameKey(t)) o.videoId!,
          ].take(3).toList(),
        ),
    ];
  }

  /// Genre from the video's tags, else from other videos of the same track;
  /// the year printed on an art track, or the year an official video came
  /// out (never the date of someone else's upload).
  Future<(String?, int?)> _videoDetails(SourceRecord r) async {
    String? genre;
    int? year;
    for (final id in [r.videoId!, ...r.peerIds]) {
      final v = await _quiet(() => online.ytmusicVideo(id));
      if (v == null) continue;
      if (id == r.videoId) {
        year = v.released ?? (r.official ? v.published : null);
      }
      genre = genreFromWords(v.tags);
      if (genre != null) break;
    }
    return (genre, year);
  }

  /// A release cover for [artist] – [title]: from answers already kept,
  /// else from YouTube Music, else from a YouTube art track.
  Future<String?> cover(String artist, String title) async {
    for (final s in tagSources) {
      if (cache?.get(s.id, artist, title) case (true, final m?)) {
        if (m.artworkUrl case final u?) return u;
      }
    }
    for (final s in const [ytMusicSource, ytVideoSource]) {
      if (!sources.contains(s)) continue;
      final (_, m) = await _ask(s, _Ticket(), artist, title);
      if (m?.artworkUrl case final u?) return u;
    }
    return null;
  }

  /// Races every item of [items], [raceWidth] at a time.
  Future<void> all<T>(
    Iterable<T> items,
    Future<bool> Function() stop,
    Future<void> Function(T) work,
  ) => runPool(items, () => raceWidth, stop, work);

  /// Ends the run: late answers are no longer kept. The statistics are
  /// added to [cat]'s totals.
  void close([Catalogue? cat]) {
    _closed = true;
    if (cat == null) return;
    final total = tagSourceTotals(cat);
    for (final e in stats.entries) {
      total[e.key]!.add(e.value.toJson());
    }
    cat.setSetting(
      _totalsSetting,
      jsonEncode({for (final e in total.entries) e.key: e.value.toJson()}),
    );
  }

  /// "Google Search won 12, YouTube won 3", for the run's summary.
  String get summary => [
    for (final s in sources)
      if (stats[s.id]!.won > 0) '${s.name} won ${stats[s.id]!.won}',
  ].join(', ');
}

String sourceName(String id) =>
    tagSources.where((s) => s.id == id).firstOrNull?.name ?? id;
