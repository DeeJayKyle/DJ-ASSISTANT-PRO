import 'dart:async';

import '../../core/catalogue.dart';
import '../../core/settings.dart';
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
  });

  final String provider, title, artist;
  final String? album, label, camelotKey, isrc;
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
  };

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
const metadataProviders = ['musicbrainz', 'deezer', 'getsongbpm', 'lastfm'];

/// Result of asking every enabled provider about one track.
class LookupResult {
  const LookupResult(this.candidates, this.errors);
  final List<MetadataCandidate> candidates;

  /// Provider → plain-language error, for those that failed.
  final Map<String, String> errors;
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
      _ => const [],
    };
  }

  /// Every enabled provider's candidates for [artist] – [title], asked
  /// concurrently.
  Future<LookupResult> lookup(String artist, String title) async {
    if (artist.trim().isEmpty || title.trim().isEmpty) {
      return const LookupResult([], {});
    }
    final errors = <String, String>{};
    final found = await Future.wait([
      for (final p in metadataProviders)
        if (enabled.contains(p))
          _ask(p, artist, title).catchError((Object e) {
            errors[p] = e is OnlineException ? e.message : '$e';
            return const <MetadataCandidate>[];
          }),
    ]);
    return LookupResult([for (final l in found) ...l], errors);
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
