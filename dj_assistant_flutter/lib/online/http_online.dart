import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../core/text.dart';
import 'online.dart';
import 'parsers.dart';

const appVersion = '3.0.0';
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
