import 'dart:async';
import 'dart:convert';

import '../../core/catalogue.dart';
import '../../core/settings.dart';
import '../../core/text.dart';
import '../../online/online.dart';
import '../../online/parsers.dart' show camelotOf;

/// What one metadata service says about a track, in one shape for every
/// provider. Handed to Gemini's Judge as evidence; never applied directly.
class MetadataCandidate {
  const MetadataCandidate({
    required this.provider,
    required this.title,
    required this.artist,
    this.album,
    this.year,
    this.label,
    this.genres = const [],
    this.bpm,
    this.camelotKey,
    this.durationMs,
    this.isrc,
    this.artworkUrl,
  });

  final String provider, title, artist;
  final String? album, label, camelotKey, isrc;

  /// A cover image of this release, when the service has one.
  final String? artworkUrl;
  final int? year, durationMs;
  final List<String> genres;
  final double? bpm;

  Map<String, Object?> toJson() => {
    'provider': provider,
    'title': title,
    'artist': artist,
    'album': ?album,
    'year': ?year,
    'label': ?label,
    if (genres.isNotEmpty) 'genres': genres,
    'bpm': ?bpm,
    'camelot_key': ?camelotKey,
    'duration_sec': ?(durationMs == null ? null : (durationMs! / 1000).round()),
    'isrc': ?isrc,
    'artwork_url': ?artworkUrl,
  };

  static MetadataCandidate? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = j['title'], a = j['artist'], pr = j['provider'];
    if (t is! String || a is! String || pr is! String) return null;
    final d = j['duration_sec'];
    return MetadataCandidate(
      provider: pr,
      title: t,
      artist: a,
      album: j['album'] as String?,
      year: (j['year'] as num?)?.toInt(),
      label: j['label'] as String?,
      genres: [for (final g in (j['genres'] as List? ?? const [])) '$g'],
      bpm: (j['bpm'] as num?)?.toDouble(),
      camelotKey: j['camelot_key'] as String?,
      durationMs: d is num ? (d * 1000).round() : null,
      isrc: j['isrc'] as String?,
      artworkUrl: j['artwork_url'] as String?,
    );
  }

  static int? yearOf(String? date) {
    if (date == null || date.length < 4) return null;
    final y = int.tryParse(date.substring(0, 4));
    return y != null && y >= 1900 && y <= 2100 ? y : null;
  }

  static MetadataCandidate fromCatalog(CatalogMatch m) => MetadataCandidate(
    provider: m.source,
    title: m.title,
    artist: m.artist,
    album: m.album,
    year: yearOf(m.releaseDate),
    label: m.label,
    genres: m.genres,
    bpm: m.bpm,
    camelotKey: m.key == null ? null : camelotOf(m.key!),
    durationMs: m.durationMs,
    isrc: m.isrc,
    artworkUrl: m.artworkUrl,
  );

  static MetadataCandidate fromMusicBrainz(MbRecording r) => MetadataCandidate(
    provider: 'MusicBrainz',
    title: r.title,
    artist: r.artist,
    album: r.releaseTitle,
    year: yearOf(r.firstReleaseDate),
    label: r.label,
    genres: r.tags,
    durationMs: r.lengthMs,
    isrc: r.isrcs.firstOrNull,
  );
}

/// The services that answer track lookups, in the order they are listed.
const metadataProviders = [
  'musicbrainz',
  'deezer',
  'itunes',
  'discogs',
  'getsongbpm',
  'lastfm',
];

/// Result of asking every enabled provider about one track.
class LookupResult {
  const LookupResult(this.candidates, this.errors, {this.cached = false});
  final List<MetadataCandidate> candidates;

  /// Provider → plain-language error, for those that failed.
  final Map<String, String> errors;

  /// Answered from [LookupCache] with no request.
  final bool cached;
}

/// The Librarian's answers by artist and title, in the catalogue: a re-run,
/// a resumed run and every copy of a song ask no service again. An answer
/// is reused for [maxAge] and only while the same services are switched on.
class LookupCache {
  LookupCache(this.cat, {this.maxAge = const Duration(days: 120)});
  final Catalogue cat;
  final Duration maxAge;

  static String keyOf(String artist, String title) =>
      '${baseArtist(artist)}|${baseTitle(title)}';

  List<MetadataCandidate>? get(String key, String providers) {
    final r = cat.db.select(
      'SELECT candidates_json FROM metadata_lookup_cache '
      'WHERE lookup_key=? AND providers=? AND fetched_at>?',
      [key, providers, nowMs() - maxAge.inMilliseconds],
    );
    if (r.isEmpty) return null;
    try {
      return [
        for (final j
            in jsonDecode(r.first['candidates_json'] as String) as List)
          ?MetadataCandidate.fromJson(j),
      ];
    } on Object {
      return null;
    }
  }

  void put(String key, String providers, List<MetadataCandidate> c) =>
      cat.db.execute(
        'INSERT OR REPLACE INTO metadata_lookup_cache '
        '(lookup_key, providers, candidates_json, fetched_at) VALUES (?,?,?,?)',
        [
          key,
          providers,
          jsonEncode([for (final x in c) x.toJson()]),
          nowMs(),
        ],
      );
}

/// Do the fast services' answers already settle year, album and label?
/// When they do, MusicBrainz (one request a second) is not asked.
bool settledWithoutMusicBrainz(List<MetadataCandidate> c) {
  final years = {for (final x in c) ?x.year};
  final hasAlbum = c.any((x) => (x.album ?? '').trim().isNotEmpty);
  final hasLabel = c.any((x) => (x.label ?? '').trim().isNotEmpty);
  return years.length == 1 && hasAlbum && hasLabel;
}

/// Asks the enabled, opt-in metadata services about a track, all at once.
/// Each provider keeps its own speed limit (inside [Online]) and a failed
/// or rate-limited call is retried with exponential backoff; one provider
/// failing never hides the others' answers.
class OnlineMetadataService {
  OnlineMetadataService(
    this.online,
    this.secrets, {
    required Set<String> enabled,
    this.retries = 3,
    this.baseDelay = const Duration(seconds: 1),
  }) : enabled = enabled.intersection(metadataProviders.toSet());

  /// The providers switched on in [cat] (and holding a key, where needed).
  factory OnlineMetadataService.forCatalogue(
    Catalogue cat,
    Online online,
    Secrets secrets,
  ) => OnlineMetadataService(
    online,
    secrets,
    enabled: {
      for (final p in metadataProviders)
        if (serviceEnabled(cat, p) &&
            (!keyedServices.contains(p) || secrets.get(p) != null))
          p,
    },
  );

  final Online online;
  final Secrets secrets;
  final Set<String> enabled;
  final int retries;
  final Duration baseDelay;

  /// Ask MusicBrainz and GetSongBPM only when they add something (see
  /// [lookup]). On by default: it is what makes big libraries fast.
  bool whenNeeded = true;

  /// Answers kept between runs (null: none).
  LookupCache? cache;

  /// The switched-on providers, as one cache key part.
  String get providerKey => (enabled.toList()..sort()).join(',');

  bool get isEmpty => enabled.isEmpty;

  static bool _retryable(OnlineException e) {
    final m = e.message.toLowerCase();
    return m.contains('busy') ||
        m.contains('too many') ||
        m.contains('timed out') ||
        m.contains('rate') ||
        m.contains('network error');
  }

  /// [f] with up to [retries] retries, waiting 1 s, 2 s, 4 s… between.
  Future<T> withBackoff<T>(Future<T> Function() f) async {
    var wait = baseDelay;
    for (var attempt = 0; ; attempt++) {
      try {
        return await f();
      } on OnlineException catch (e) {
        if (attempt >= retries || !_retryable(e)) rethrow;
        await Future<void>.delayed(wait);
        wait *= 2;
      }
    }
  }

  Future<List<MetadataCandidate>> _ask(
    String provider,
    String artist,
    String title,
  ) async {
    final key = secrets.get(provider) ?? '';
    return switch (provider) {
      'musicbrainz' => [
        for (final r in await withBackoff(
          () => online.musicbrainzRecordings(artist, title),
        ))
          if (r.score >= 80) MetadataCandidate.fromMusicBrainz(r),
      ].take(3).toList(),
      'deezer' => [
        for (final m in await withBackoff(
          () => online.deezerLookup(artist, title),
        ))
          MetadataCandidate.fromCatalog(m),
      ],
      'getsongbpm' => [
        for (final m in await withBackoff(
          () => online.getSongBpmLookup(key, artist, title),
        ))
          MetadataCandidate.fromCatalog(m),
      ].take(2).toList(),
      'lastfm' => [
        if (await withBackoff(() => online.lastfmTrack(key, artist, title))
            case final m?)
          MetadataCandidate.fromCatalog(m),
      ],
      'itunes' => [
        for (final m in await withBackoff(
          () => online.itunesLookup(artist, title),
        ))
          MetadataCandidate.fromCatalog(m),
      ],
      'discogs' => [
        for (final m in await withBackoff(
          () => online.discogsLookup(key, artist, title),
        ))
          MetadataCandidate.fromCatalog(m),
      ],
      _ => const [],
    };
  }

  /// The enabled providers' candidates for [artist] – [title].
  ///
  /// With [whenNeeded] on, the fast services (Deezer, Last.fm) are asked
  /// first and together; GetSongBPM only when the track still lacks a BPM or
  /// key ([needBpmKey]); iTunes and Discogs, then MusicBrainz, only when the
  /// others leave year, album or label open or disagree. Answers are kept in
  /// [cache].
  Future<LookupResult> lookup(
    String artist,
    String title, {
    bool needBpmKey = true,
  }) async {
    if (artist.trim().isEmpty || title.trim().isEmpty) {
      return const LookupResult([], {});
    }
    final key = LookupCache.keyOf(artist, title);
    if (cache?.get(key, providerKey) case final hit?) {
      return LookupResult(hit, const {}, cached: true);
    }
    final errors = <String, String>{};
    Future<List<MetadataCandidate>> ask(String p) =>
        _ask(p, artist, title).catchError((Object e) {
          errors[p] = e is OnlineException ? e.message : '$e';
          return const <MetadataCandidate>[];
        });
    final List<MetadataCandidate> out;
    if (!whenNeeded) {
      out = [
        for (final l in await Future.wait([
          for (final p in metadataProviders)
            if (enabled.contains(p)) ask(p),
        ]))
          ...l,
      ];
    } else {
      final first = [
        for (final p in const ['deezer', 'lastfm'])
          if (enabled.contains(p)) p,
        if (needBpmKey && enabled.contains('getsongbpm')) 'getsongbpm',
      ];
      out = [
        for (final l in await Future.wait([for (final p in first) ask(p)]))
          ...l,
      ];
      // the slower catalogues only when the fast ones left something open:
      // iTunes (about 20 a minute) and Discogs together, then MusicBrainz
      final second = [
        for (final p in const ['itunes', 'discogs'])
          if (enabled.contains(p)) p,
      ];
      if (second.isNotEmpty && !settledWithoutMusicBrainz(out)) {
        for (final l in await Future.wait([for (final p in second) ask(p)])) {
          out.addAll(l);
        }
      }
      if (enabled.contains('musicbrainz') && !settledWithoutMusicBrainz(out)) {
        out.addAll(await ask('musicbrainz'));
      }
    }
    // a failed provider is asked again next run, so only clean answers stay
    if (errors.isEmpty) cache?.put(key, providerKey, out);
    return LookupResult(out, errors);
  }

  /// Last.fm's similar tracks for Discovery (empty when Last.fm is off).
  Future<List<(String, String, double)>> similar(
    String artist,
    String title,
  ) async {
    if (!enabled.contains('lastfm')) return const [];
    final key = secrets.get('lastfm') ?? '';
    return withBackoff(() => online.lastfmSimilar(key, artist, title));
  }
}
