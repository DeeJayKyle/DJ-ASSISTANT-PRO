import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../core/genres.dart';
import 'gemini_api.dart';
import 'online.dart';
import 'parsers.dart';
import 'youtube_music.dart';

const appVersion = '3.2.0';
const userAgent =
    'DJAssistant/$appVersion ( https://github.com/DeeJayKyle/DJ-ASSISTANT-PRO )';

http.Client _client() {
  final c = HttpClient()
    ..userAgent = userAgent
    ..connectionTimeout = const Duration(seconds: 20);
  c.findProxy = HttpClient.findProxyFromEnvironment;
  return IOClient(c);
}

/// The online services' HTTP client (Gemini's listening has its own, see
/// lib/services/cloud/). Requests to one service are spaced apart.
class HttpOnline extends Online {
  HttpOnline({http.Client? client}) : web = client ?? _client();

  final http.Client web;

  final _last = <String, DateTime>{};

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

  /// One YouTube Music request (see youtube_music.dart).
  Future<Object?> _yt(String method, Map<String, Object?> more) async {
    await throttle('ytmusic', const Duration(milliseconds: 150));
    final r = await _send(
      () => web.post(
        Uri.parse('$ytMusicApi/$method?alt=json&prettyPrint=false'),
        headers: const {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'Origin': 'https://music.youtube.com',
          // "only what is necessary", so no consent page gets in between
          'Cookie': 'SOCS=CAI',
        },
        body: jsonEncode(ytMusicBody(DateTime.now(), more)),
      ),
      prefix: 'YouTube',
    );
    if (r.statusCode == 429 || r.statusCode == 403 || r.statusCode == 401) {
      throw SourceDownException(
        'YouTube is refusing lookups at the moment (HTTP ${r.statusCode})',
      );
    }
    if (r.statusCode >= 400) {
      throw OnlineException('YouTube error (HTTP ${r.statusCode})');
    }
    return _json(r);
  }

  @override
  Future<List<YtItem>> ytmusicSongs(String query) async => parseYtSearch(
    await _yt('search', {'query': query, 'params': ytSongsFilter}),
  );

  @override
  Future<List<YtItem>> ytmusicVideos(String query) async => parseYtSearch(
    await _yt('search', {'query': query, 'params': ytVideosFilter}),
  );

  @override
  Future<int?> ytmusicAlbumYear(String albumId) async =>
      parseYtAlbumYear(await _yt('browse', {'browseId': albumId}));

  @override
  Future<YtVideoInfo> ytmusicVideo(String videoId) async => parseYtVideo(
    await _yt('player', {
      'videoId': videoId,
      'playbackContext': {
        'contentPlaybackContext': {
          'signatureTimestamp':
              DateTime.now().millisecondsSinceEpoch ~/ 86400000 - 1,
        },
      },
    }),
  );

  /// Gemini answering from a live Google search. The key goes in a header,
  /// never in the address.
  @override
  Future<GoogleTrack?> googleTrack(
    String apiKey,
    String artist,
    String title, {
    String? fileName,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final r = await _send(
        () => web.post(
          Uri.parse('$geminiApiBase/models/$geminiFlashModel:generateContent'),
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': apiKey,
          },
          body: jsonEncode({
            'contents': [
              {
                'role': 'user',
                'parts': [
                  {
                    'text': fileName == null
                        ? googleTrackPrompt(artist, title, djGenres)
                        : googleDeepPrompt(artist, title, fileName, djGenres),
                  },
                ],
              },
            ],
            'tools': [
              {'google_search': <String, Object?>{}},
            ],
            'generationConfig': {
              'thinkingConfig': {
                'thinkingLevel': fileName == null ? 'low' : 'medium',
              },
            },
          }),
        ),
        timeout: Duration(seconds: fileName == null ? 40 : 90),
        prefix: 'Google Search',
      );
      if (r.statusCode == 429) {
        // "slow down for a moment" is waited out once; a used-up daily
        // quota is not
        final wait = _retryAfter(r);
        if (attempt == 0 && wait != null) {
          await Future<void>.delayed(wait);
          continue;
        }
        throw SourceDownException(
          'the Google Search quota of your Gemini key is used up',
        );
      }
      final body = _json(r);
      if (r.statusCode >= 500) {
        throw OnlineException(
          'Google Search is having trouble (HTTP ${r.statusCode})',
        );
      }
      if (r.statusCode >= 400) {
        throw SourceDownException(
          'Google Search refused the request: '
          '${str(at(body, 'error/message')) ?? 'HTTP ${r.statusCode}'}',
        );
      }
      return parseGoogleTrack(body);
    }
  }

  /// How long Gemini asks to wait, when that is at most a minute and it is
  /// not a daily limit.
  static Duration? _retryAfter(http.Response r) {
    final text = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (RegExp('per ?day', caseSensitive: false).hasMatch(text)) return null;
    final s = RegExp(r'"retryDelay":\s*"(\d+)(?:\.\d+)?s"')
        .firstMatch(text)?[1];
    final n = s == null ? null : int.parse(s) + 1;
    return n == null || n > 61 ? null : Duration(seconds: n);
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
