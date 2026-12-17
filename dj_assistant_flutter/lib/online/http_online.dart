import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../core/text.dart';
import 'online.dart';
import 'parsers.dart';

const appVersion = '3.1.0';
const userAgent =
    'DJAssistant/$appVersion ( https://github.com/DeeJayKyle/DJ-ASSISTANT-PRO )';

http.Client _client() {
  final c = HttpClient()
    ..userAgent = userAgent
    ..connectionTimeout = const Duration(seconds: 20);
  c.findProxy = HttpClient.findProxyFromEnvironment;
  return IOClient(c);
}

/// The metadata services' HTTP client (Gemini has its own, see
/// lib/services/cloud/). Each provider's fair-use rules are kept:
/// MusicBrainz one request a second with a descriptive User-Agent, Deezer
/// 50 per 5 s, GetSongBPM well under 3,000 an hour, Last.fm 5 a second.
class HttpOnline extends Online {
  HttpOnline({http.Client? client}) : web = client ?? _client();

  final http.Client web;

  final _last = <String, DateTime>{};

  /// Album and artist pages already fetched this session: tracks of the
  /// same album or artist reuse them instead of asking again.
  final _deezerAlbums = <int, Object?>{};

  static void _bound(Map<Object, Object?> m) {
    if (m.length > 5000) m.clear();
  }

  /// Waits so calls through [slot] are at least [gap] apart.
  Future<void> throttle(String slot, Duration gap) async {
    final now = DateTime.now();
    final last = _last[slot];
    var wait = Duration.zero;
    if (last != null && last.add(gap).isAfter(now)) {
      wait = last.add(gap).difference(now);
    }
    _last[slot] = now.add(wait);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
  }

  Uri _uri(String url, [Map<String, String> q = const {}]) {
    final u = Uri.parse(url);
    return q.isEmpty
        ? u
        : u.replace(queryParameters: {...u.queryParameters, ...q});
  }

  Future<http.Response> _send(
    Future<http.Response> Function() f, {
    Duration timeout = const Duration(seconds: 20),
    String prefix = 'network error',
  }) async {
    try {
      return await f().timeout(timeout);
    } on TimeoutException {
      throw OnlineException('$prefix: timed out');
    } on Exception catch (e) {
      throw OnlineException('$prefix: $e');
    }
  }

  Object? _json(http.Response r) {
    try {
      return jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException catch (e) {
      throw OnlineException('unexpected response (${r.statusCode}): $e');
    }
  }

  Future<Object?> getJson(
    String url, [
    Map<String, String> q = const {},
  ]) async {
    final r = await _send(
      () => web.get(_uri(url, q), headers: {'Accept': 'application/json'}),
    );
    final body = _json(r);
    if (r.statusCode == 503 || r.statusCode == 429) {
      throw OnlineException(
        'the service is busy (rate limited); try again in a minute',
      );
    }
    if (r.statusCode >= 400) {
      final msg =
          str(at(body, 'message')) ??
          str(at(body, 'error/message')) ??
          'request failed';
      throw OnlineException('$msg (HTTP ${r.statusCode})');
    }
    return body;
  }

  Future<void> _mb() => throttle('mb', const Duration(milliseconds: 1050));

  @override
  Future<List<MbRecording>> musicbrainzRecordings(
    String artist,
    String title,
  ) async {
    await _mb();
    final v = await getJson('https://musicbrainz.org/ws/2/recording', {
      'query':
          'recording:${luceneQuote(title)} AND artist:${luceneQuote(artist)}',
      'fmt': 'json',
      'limit': '5',
    });
    return parseMbRecordings(v);
  }

  Future<List<CatalogMatch>> deezer(String artist, String title) async {
    const gap = Duration(milliseconds: 150);
    await throttle('deezer', gap);
    final v = await getJson('https://api.deezer.com/search', {
      'q': '$artist $title',
      'limit': '10',
    });
    if (str(at(v, 'error/message')) case final e?) {
      throw OnlineException('Deezer: $e');
    }
    final wantT = baseTitle(title), wantA = baseArtist(artist);
    final hits = list(at(v, 'data'))
        .where((t) {
          final sameT =
              baseTitle(str(at(t, 'title')) ?? '') == wantT ||
              baseTitle(str(at(t, 'title_short')) ?? '') == wantT;
          final a = str(at(t, 'artist/name'));
          return sameT && a != null && baseArtist(a) == wantA;
        })
        .take(3)
        .toList();
    if (hits.isEmpty) return [];
    CatalogMatch? main;
    for (var i = 0; i < hits.length; i++) {
      await throttle('deezer', gap);
      final t = await getJson(
        'https://api.deezer.com/track/${integer(at(hits[i], 'id')) ?? 0}',
      );
      if (i == 0) {
        final albumId = integer(at(t, 'album/id')) ?? 0;
        Object? album = _deezerAlbums[albumId];
        if (albumId > 0 && !_deezerAlbums.containsKey(albumId)) {
          await throttle('deezer', gap);
          try {
            album = await getJson('https://api.deezer.com/album/$albumId');
            _bound(_deezerAlbums);
            _deezerAlbums[albumId] = album;
          } on OnlineException {
            album = null;
          }
        }
        main = parseDeezer(t, album);
        if (main?.bpm != null) break;
      } else if (parseDeezer(t, null) case final other?) {
        // Deezer lists a tempo on some editions only: borrow one of the same length.
        final a = other.durationMs, b = main?.durationMs;
        final sameLen = a != null && b != null && (a - b).abs() <= 3000;
        if (sameLen && other.bpm != null) {
          main?.bpm = other.bpm;
          break;
        }
      }
    }
    return [?main];
  }

  @override
  Future<List<CatalogMatch>> deezerLookup(String artist, String title) =>
      deezer(artist, title);

  @override
  Future<List<CatalogMatch>> itunesLookup(String artist, String title) async {
    // Apple asks for about 20 searches a minute.
    await throttle('itunes', const Duration(milliseconds: 3100));
    final v = await getJson('https://itunes.apple.com/search', {
      'term': '${artist.replaceFirst(RegExp(r'\s*\([^)]+\)\s*$'), '')} $title'
          .trim(),
      'media': 'music',
      'entity': 'song',
      'limit': '10',
    });
    final wantT = baseTitle(title), wantA = baseArtist(artist);
    final hits = parseItunes(v).where((m) {
      final a = baseArtist(m.artist);
      return baseTitle(m.title) == wantT &&
          (a == wantA || a.contains(wantA) || wantA.contains(a));
    }).toList();
    // the original release before compilations
    hits.sort((x, y) => (x.album == null ? 1 : 0) - (y.album == null ? 1 : 0));
    return hits.take(2).toList();
  }

  @override
  Future<List<CatalogMatch>> discogsLookup(
    String token,
    String artist,
    String title,
  ) async {
    // 60 requests a minute with a token.
    await throttle('discogs', const Duration(milliseconds: 1100));
    final r = await _send(
      () => web.get(
        _uri('https://api.discogs.com/database/search', {
          'type': 'release',
          'artist': artist,
          'track': title,
          'per_page': '5',
        }),
        headers: {
          'Accept': 'application/json',
          'Authorization': 'Discogs token=$token',
        },
      ),
      prefix: 'Discogs',
    );
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw OnlineException(
        'Discogs rejected the token. Check it on the Analyse page.',
      );
    }
    if (r.statusCode == 429) {
      throw OnlineException('Discogs: too many requests, try again later');
    }
    if (r.statusCode >= 400) {
      throw OnlineException('Discogs error (HTTP ${r.statusCode})');
    }
    final wantA = baseArtist(artist);
    return parseDiscogs(_json(r), artist, title)
        .where((m) {
          final a = baseArtist(m.artist);
          return a == wantA || a.contains(wantA) || wantA.contains(a);
        })
        .take(2)
        .toList();
  }

  @override
  Future<Uint8List> fetchBytes(String url, {int maxBytes = 4 << 20}) async {
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https') {
      throw OnlineException('only https images are fetched');
    }
    final req = http.Request('GET', u);
    final http.StreamedResponse res;
    try {
      res = await web.send(req).timeout(const Duration(seconds: 20));
    } on Exception catch (e) {
      throw OnlineException('download failed: $e');
    }
    if (res.statusCode >= 400) {
      throw OnlineException('download failed (HTTP ${res.statusCode})');
    }
    final out = BytesBuilder(copy: false);
    await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
      out.add(chunk);
      if (out.length > maxBytes) {
        throw OnlineException('the image is too large');
      }
    }
    return out.takeBytes();
  }

  @override
  Future<List<CatalogMatch>> getSongBpmLookup(
    String apiKey,
    String artist,
    String title,
  ) async {
    // No published limit: stay well under 3,000 an hour.
    await throttle('getsongbpm', const Duration(milliseconds: 1300));
    final r = await _send(
      () => web.get(
        _uri('https://api.getsongbpm.com/search/', {
          'type': 'both',
          'lookup': 'song:$title artist:$artist',
          'limit': '5',
        }),
        headers: {'Accept': 'application/json', 'X-API-KEY': apiKey},
      ),
    );
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw OnlineException(
        'GetSongBPM rejected the API key. Check it on the Analyse page.',
      );
    }
    if (r.statusCode == 429) {
      throw OnlineException('GetSongBPM: too many requests, try again later');
    }
    if (r.statusCode >= 400) {
      throw OnlineException('GetSongBPM error (HTTP ${r.statusCode})');
    }
    final wantT = baseTitle(title), wantA = baseArtist(artist);
    return [
      for (final m in parseGetSongBpm(_json(r)))
        if (baseTitle(m.title) == wantT &&
            (m.artist.isEmpty || baseArtist(m.artist) == wantA))
          m,
    ];
  }

  Future<Object?> _lastfm(String apiKey, Map<String, String> q) async {
    // Last.fm asks for no more than five requests a second per key.
    await throttle('lastfm', const Duration(milliseconds: 220));
    final v = await getJson('https://ws.audioscrobbler.com/2.0/', {
      ...q,
      'api_key': apiKey,
      'format': 'json',
      'autocorrect': '1',
    });
    final code = integer(at(v, 'error'));
    if (code == 10 || code == 26) {
      throw OnlineException(
        'Last.fm rejected the API key. Check it on the Analyse page.',
      );
    }
    if (code == 29) {
      throw OnlineException('Last.fm: too many requests, try again later');
    }
    if (code == 6) return null; // track not found
    if (code != null) {
      throw OnlineException(
        'Last.fm: ${str(at(v, 'message')) ?? 'error $code'}',
      );
    }
    return v;
  }

  @override
  Future<CatalogMatch?> lastfmTrack(
    String apiKey,
    String artist,
    String title,
  ) async => parseLastFmTrack(
    await _lastfm(apiKey, {
      'method': 'track.getInfo',
      'artist': artist,
      'track': title,
    }),
  );

  @override
  Future<List<(String, String, double)>> lastfmSimilar(
    String apiKey,
    String artist,
    String title,
  ) async => parseLastFmSimilar(
    await _lastfm(apiKey, {
      'method': 'track.getSimilar',
      'artist': artist,
      'track': title,
      'limit': '25',
    }),
  );

  String? _spotifyToken;
  DateTime _spotifyTokenUntil = DateTime.fromMillisecondsSinceEpoch(0);
  String? _spotifyTokenFor;

  /// An app token (client credentials flow), reused until it expires.
  Future<String> _spotifyAuth(String credentials) async {
    if (_spotifyToken != null &&
        _spotifyTokenFor == credentials &&
        DateTime.now().isBefore(_spotifyTokenUntil)) {
      return _spotifyToken!;
    }
    final i = credentials.indexOf(':');
    if (i <= 0 || i == credentials.length - 1) {
      throw OnlineException(
        'Spotify needs "Client ID:Client secret" from your app at '
        'developer.spotify.com.',
      );
    }
    final r = await _send(
      () => web.post(
        Uri.parse('https://accounts.spotify.com/api/token'),
        headers: {
          'Authorization': 'Basic ${base64.encode(utf8.encode(credentials))}',
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: 'grant_type=client_credentials',
      ),
      prefix: 'Spotify',
    );
    final v = _json(r);
    if (r.statusCode == 400 || r.statusCode == 401) {
      throw OnlineException(
        'Spotify rejected the app credentials. Check them on the Discovery page.',
      );
    }
    final token = str(at(v, 'access_token'));
    if (r.statusCode >= 400 || token == null) {
      throw OnlineException('Spotify sign-in failed (HTTP ${r.statusCode})');
    }
    final secs = integer(at(v, 'expires_in')) ?? 3600;
    _spotifyToken = token;
    _spotifyTokenFor = credentials;
    _spotifyTokenUntil = DateTime.now().add(Duration(seconds: secs - 60));
    return token;
  }

  Future<Object?> _spotifyGet(String token, String url) async {
    await throttle('spotify', const Duration(milliseconds: 120));
    final r = await _send(
      () => web.get(
        Uri.parse(url),
        headers: {
          'Authorization': 'Bearer $token',
          'Accept': 'application/json',
        },
      ),
      prefix: 'Spotify',
    );
    final v = _json(r);
    if (r.statusCode == 404) {
      throw OnlineException(
        'Spotify could not find that playlist or album. Private playlists '
        'and some playlists made by Spotify itself cannot be read by apps; '
        'make a copy of it in your own account, or export it as CSV.',
      );
    }
    if (r.statusCode == 429) {
      throw OnlineException('Spotify: too many requests, try again later');
    }
    if (r.statusCode >= 400) {
      throw OnlineException(
        'Spotify: ${str(at(v, 'error/message')) ?? 'error'} (HTTP ${r.statusCode})',
      );
    }
    return v;
  }

  @override
  Future<RemotePlaylist> spotifyPlaylist(
    String credentials,
    String kind,
    String id,
  ) async {
    final token = await _spotifyAuth(credentials);
    const api = 'https://api.spotify.com/v1';
    final out = <RemoteTrack>[];
    RemoteTrack? track(Object? t, {String? album}) {
      final name = str(at(t, 'name'));
      if (name == null) return null;
      return RemoteTrack(
        title: name,
        artist: [for (final a in list(at(t, 'artists'))) ?str(at(a, 'name'))]
            .join(', '),
        album: album ?? str(at(t, 'album/name')),
        durationMs: integer(at(t, 'duration_ms')),
        isrc: str(at(t, 'external_ids/isrc')),
      );
    }

    if (kind == 'album') {
      final a = await _spotifyGet(token, '$api/albums/$id');
      final name = str(at(a, 'name')) ?? 'Spotify album';
      Object? page = at(a, 'tracks');
      while (page != null) {
        for (final t in list(at(page, 'items'))) {
          if (track(t, album: name) case final x?) out.add(x);
        }
        final next = str(at(page, 'next'));
        page = next == null || out.length >= 2000
            ? null
            : await _spotifyGet(token, next);
      }
      return RemotePlaylist(name, out);
    }
    final pl = await _spotifyGet(token, '$api/playlists/$id?fields=name');
    final name = str(at(pl, 'name')) ?? 'Spotify playlist';
    String? next =
        '$api/playlists/$id/tracks?limit=100&fields='
        'items(track(name,duration_ms,artists(name),album(name),external_ids(isrc))),next';
    while (next != null && out.length < 5000) {
      final page = await _spotifyGet(token, next);
      for (final it in list(at(page, 'items'))) {
        if (track(at(it, 'track')) case final x?) out.add(x);
      }
      next = str(at(page, 'next'));
    }
    return RemotePlaylist(name, out);
  }

  Future<Object?> _youtubeGet(Map<String, String> q, String apiKey) async {
    await throttle('youtube', const Duration(milliseconds: 100));
    final r = await _send(
      () => web.get(
        _uri('https://www.googleapis.com/youtube/v3/${q.remove('_')}', {
          ...q,
          'key': apiKey,
        }),
        headers: {'Accept': 'application/json'},
      ),
      prefix: 'YouTube',
    );
    final v = _json(r);
    if (r.statusCode == 400 || r.statusCode == 403) {
      final reason = str(at(v, 'error/message')) ?? 'request refused';
      throw OnlineException(
        reason.contains('quota')
            ? 'YouTube: the API key\'s daily quota is used up; try tomorrow'
            : 'YouTube refused the request: $reason. Check the API key on the '
                  'Discovery page.',
      );
    }
    if (r.statusCode == 404) {
      throw OnlineException(
        'YouTube could not find that playlist (private playlists cannot be read).',
      );
    }
    if (r.statusCode >= 400) {
      throw OnlineException('YouTube error (HTTP ${r.statusCode})');
    }
    return v;
  }

  @override
  Future<RemotePlaylist> youtubePlaylist(String apiKey, String id) async {
    final pl = await _youtubeGet({
      '_': 'playlists',
      'part': 'snippet',
      'id': id,
    }, apiKey);
    final first = list(at(pl, 'items')).firstOrNull;
    if (first == null) {
      throw OnlineException(
        'YouTube could not find that playlist (private playlists cannot be read).',
      );
    }
    final name = str(at(first, 'snippet/title')) ?? 'YouTube playlist';
    final out = <RemoteTrack>[];
    String? token;
    do {
      final page = await _youtubeGet({
        '_': 'playlistItems',
        'part': 'snippet',
        'maxResults': '50',
        'playlistId': id,
        'pageToken': ?token,
      }, apiKey);
      for (final it in list(at(page, 'items'))) {
        final title = str(at(it, 'snippet/title'));
        if (title == null ||
            title == 'Deleted video' ||
            title == 'Private video') {
          continue;
        }
        out.add(
          RemoteTrack(
            title: title,
            channel: str(at(it, 'snippet/videoOwnerChannelTitle')),
          ),
        );
      }
      token = str(at(page, 'nextPageToken'));
    } while (token != null && out.length < 5000);
    return RemotePlaylist(name, out);
  }

  @override
  Future<RemoteVideo> youtubeVideo(String apiKey, String id) async {
    final v = await _youtubeGet({
      '_': 'videos',
      'part': 'snippet',
      'id': id,
    }, apiKey);
    final first = list(at(v, 'items')).firstOrNull;
    if (first == null) {
      throw OnlineException(
        'YouTube could not find that video (private videos cannot be read).',
      );
    }
    final comments = <String>[];
    try {
      final c = await _youtubeGet({
        '_': 'commentThreads',
        'part': 'snippet',
        'videoId': id,
        'order': 'relevance',
        'textFormat': 'plainText',
        'maxResults': '20',
      }, apiKey);
      for (final it in list(at(c, 'items'))) {
        final t = str(at(it, 'snippet/topLevelComment/snippet/textDisplay'));
        if (t != null) comments.add(t);
      }
    } on OnlineException {
      // comments turned off: the description alone
    }
    return RemoteVideo(
      str(at(first, 'snippet/title')) ?? 'YouTube mix',
      str(at(first, 'snippet/description')) ?? '',
      comments,
    );
  }

  @override
  Future<void> download(
    String url,
    String dest,
    bool Function(int bytes) progress,
  ) async {
    final f = File(dest);
    final have = f.existsSync() ? f.lengthSync() : 0;
    final req = http.Request('GET', Uri.parse(url));
    if (have > 0) req.headers['Range'] = 'bytes=$have-';
    final http.StreamedResponse res;
    try {
      res = await web.send(req).timeout(const Duration(seconds: 20));
    } on Exception catch (e) {
      throw OnlineException('download failed: $e');
    }
    if (res.statusCode == 416) return; // already complete
    if (res.statusCode >= 400) {
      throw OnlineException('download failed (HTTP ${res.statusCode})');
    }
    // 206 resumes; 200 means the server sent the whole file again
    final resumed = res.statusCode == 206;
    final out = f.openSync(mode: resumed ? FileMode.append : FileMode.write);
    var written = resumed ? have : 0;
    try {
      await for (final chunk in res.stream.timeout(
        const Duration(seconds: 120),
      )) {
        out.writeFromSync(chunk);
        written += chunk.length;
        if (!progress(written)) break;
      }
    } on TimeoutException {
      throw OnlineException('download interrupted: no data for 2 minutes');
    } on Exception catch (e) {
      throw OnlineException('download interrupted: $e');
    } finally {
      out.closeSync();
    }
  }
}
