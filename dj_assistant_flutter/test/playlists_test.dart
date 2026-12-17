import 'dart:convert';
import 'dart:io';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/crates.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/core/serato_library.dart';
import 'package:dj_assistant/core/settings.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/services/cloud/cloud_crew.dart' show fillFromNames;
import 'package:dj_assistant/services/cloud/discovery.dart';
import 'package:dj_assistant/services/cloud/playlists.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

/// A Spotify playlist with one song the library has and one it lacks.
class FakePlaylists extends Online {
  final asked = <String>[];
  var extra = false;

  @override
  Future<RemotePlaylist> spotifyPlaylist(
    String credentials,
    String kind,
    String id,
  ) async {
    asked.add('spotify:$kind:$id:$credentials');
    return RemotePlaylist('Sunday Warm-up', [
      const RemoteTrack(title: 'Sunrise Groove', artist: 'Lagos Lights'),
      const RemoteTrack(title: 'Not Owned', artist: 'Some Artist, Feat'),
      if (extra)
        const RemoteTrack(title: 'Also Not Owned', artist: 'Another Artist'),
    ]);
  }

  @override
  Future<RemoteVideo> youtubeVideo(String apiKey, String id) async {
    asked.add('video:$id');
    return const RemoteVideo(
      'Sunday Session Mix 2026',
      'My sunday session!\n\nTracklist:\n00:00 Lagos Lights - Sunrise Groove\n'
          '04:12 ID - ID\n08:30 Not Owned - Somebody\n'
          '12:01 Third Artist - Third Song (Extended Mix)\nFollow me on IG',
    );
  }

  @override
  Future<RemotePlaylist> youtubePlaylist(String apiKey, String id) async =>
      const RemotePlaylist('YT mix', [
        RemoteTrack(title: 'Lagos Lights - Sunrise Groove (Official Video)'),
      ]);
}

void main() {
  group('links', () {
    test('Spotify playlists and albums, web and app links', () {
      final a = parsePlaylistLink(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc',
      )!;
      expect(
        (a.source, a.kind, a.id),
        ('spotify', 'playlist', '37i9dQZF1DXcBWIGoYBM5M'),
      );
      final b = parsePlaylistLink(
        'open.spotify.com/intl-de/album/4aawyAB9vmqN3uQ7FjRGTy',
      )!;
      expect((b.kind, b.id), ('album', '4aawyAB9vmqN3uQ7FjRGTy'));
      expect(
        parsePlaylistLink('spotify:album:4aawyAB9vmqN3uQ7FjRGTy')?.kind,
        'album',
      );
    });

    test('YouTube and YouTube Music playlists', () {
      for (final l in [
        'https://www.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI',
        'https://music.youtube.com/playlist?list=OLAK5uy_kgVMy2ZXH4fGqB5r8',
        'https://www.youtube.com/watch?v=abc&list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI',
      ]) {
        expect(parsePlaylistLink(l)?.source, 'youtube', reason: l);
      }
      expect(parsePlaylistLink('https://www.youtube.com/watch?v=abc'), isNull);
      for (final l in [
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        'https://youtu.be/dQw4w9WgXcQ?t=42',
        'https://www.youtube.com/live/dQw4w9WgXcQ',
        'm.youtube.com/watch?v=dQw4w9WgXcQ&feature=share',
      ]) {
        final r = parsePlaylistLink(l);
        expect((r?.kind, r?.id), ('mix', 'dQw4w9WgXcQ'), reason: l);
      }
      expect(parsePlaylistLink('https://example.com/playlist/x'), isNull);
    });

    test('songs become artist and title', () {
      expect(
        lineOf(const RemoteTrack(title: 'Drive', artist: 'Black Coffee, X')),
        isA<TracklistLine>()
            .having((l) => l.artist, 'artist', 'Black Coffee')
            .having((l) => l.title, 'title', 'Drive'),
      );
      final yt = lineOf(
        const RemoteTrack(title: 'Black Coffee - Drive (Official Video)'),
      )!;
      expect((yt.artist, yt.title), ('Black Coffee', 'Drive'));
      final topic = lineOf(
        const RemoteTrack(title: 'Drive', channel: 'Black Coffee - Topic'),
      )!;
      expect((topic.artist, topic.title), ('Black Coffee', 'Drive'));
      final links = storeSearchLinks(const TracklistLine('A B', 'C'));
      expect(links['Beatport'], 'https://www.beatport.com/search?q=A+B+C');
      expect(links.values.every((u) => u.startsWith('https://')), isTrue);
    });
  });

  group('HttpOnline', () {
    test('Spotify: app token, playlist name and pages of songs', () async {
      final seen = <String>[];
      final web = MockClient((r) async {
        seen.add('${r.method} ${r.url.host}${r.url.path}');
        if (r.url.host == 'accounts.spotify.com') {
          expect(
            r.headers['Authorization'],
            'Basic ${base64.encode(utf8.encode('id:secret'))}',
          );
          expect(r.body, 'grant_type=client_credentials');
          return http.Response('{"access_token":"tok","expires_in":3600}', 200);
        }
        expect(r.headers['Authorization'], 'Bearer tok');
        if (r.url.path.endsWith('/tracks')) {
          final page2 = r.url.queryParameters['offset'] == '100';
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'track': {
                    'name': page2 ? 'Two' : 'One',
                    'duration_ms': 1000,
                    'artists': [
                      {'name': 'A'},
                      {'name': 'B'},
                    ],
                    'album': {'name': 'Alb'},
                    'external_ids': {'isrc': 'GB1234567890'},
                  },
                },
                {'track': null},
              ],
              'next': page2 ? null : 'https://api.spotify.com/v1/playlists/PL1234567890/tracks?offset=100',
            }),
            200,
          );
        }
        return http.Response('{"name":"My list"}', 200);
      });
      final pl = await HttpOnline(client: web)
          .spotifyPlaylist('id:secret', 'playlist', 'PL1234567890');
      expect(pl.name, 'My list');
      expect([for (final t in pl.tracks) t.title], ['One', 'Two']);
      expect(pl.tracks.first.artist, 'A, B');
      expect(pl.tracks.first.isrc, 'GB1234567890');
      // one token for every request
      expect(seen.where((x) => x.contains('accounts')).length, 1);
    });

    test('Spotify: bad credentials are explained', () async {
      final web = MockClient(
        (r) async => http.Response('{"error":"invalid_client"}', 400),
      );
      await expectLater(
        HttpOnline(client: web)
            .spotifyPlaylist('id:bad', 'album', 'X1234567890'),
        throwsA(
          isA<OnlineException>().having(
            (e) => e.message,
            'message',
            contains('rejected the app credentials'),
          ),
        ),
      );
      await expectLater(
        HttpOnline(client: web).spotifyPlaylist('no-colon', 'album', 'X1'),
        throwsA(isA<OnlineException>()),
      );
    });

    test('YouTube: playlist title and pages of videos, key in query', () async {
      final web = MockClient((r) async {
        expect(r.url.host, 'www.googleapis.com');
        expect(r.url.queryParameters['key'], 'yt-key');
        if (r.url.path.endsWith('/playlists')) {
          return http.Response(
            '{"items":[{"snippet":{"title":"Club mix"}}]}',
            200,
          );
        }
        final page2 = r.url.queryParameters['pageToken'] == 'P2';
        return http.Response(
          jsonEncode({
            'items': [
              {
                'snippet': {
                  'title': page2 ? 'Private video' : 'A - One',
                  'videoOwnerChannelTitle': 'A',
                },
              },
              if (page2)
                {
                  'snippet': {
                    'title': 'Two',
                    'videoOwnerChannelTitle': 'B - Topic',
                  },
                },
            ],
            'nextPageToken': ?(page2 ? null : 'P2'),
          }),
          200,
        );
      });
      final pl = await HttpOnline(client: web)
          .youtubePlaylist('yt-key', 'PL1234567890');
      expect(pl.name, 'Club mix');
      expect([for (final t in pl.tracks) t.title], ['A - One', 'Two']);
      expect(pl.tracks.last.channel, 'B - Topic');
    });
  });

  group('crates', () {
    late Directory music;
    late Catalogue cat;
    late Directory serato;
    late FakePlaylists online;
    late MemorySecrets secrets;

    setUp(() async {
      music = copyLibrary();
      cat = Catalogue.open(p.join(music.parent.path, 'catalogue.sqlite3'));
      RootsService(cat).add(music.path);
      await runScan(cat);
      // as the crew's Scout does: names from file names
      fillFromNames(cat, [
        for (final r in cat.db.select('SELECT id FROM tracks')) r['id'] as int,
      ]);
      serato = Directory(p.join(music.parent.path, '_Serato_'))..createSync();
      online = FakePlaylists();
      secrets = MemorySecrets();
    });

    tearDown(() {
      cat.close();
      music.parent.deleteSync(recursive: true);
    });

    test('a link needs its service on and its key', () async {
      final pc = PlaylistCrates(cat);
      await expectLater(
        pc.importLink(
          'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
          online,
          secrets,
        ),
        throwsA(isA<PlaylistException>()),
      );
      expect(online.asked, isEmpty);
      await expectLater(
        pc.importLink('https://example.com/x', online, secrets),
        throwsA(isA<PlaylistException>()),
      );
    });

    test('a YouTube DJ mix becomes a crate from its tracklist', () async {
      SettingsService(cat, secrets)
        ..setSecret('youtube', 'yt-key')
        ..setService('youtube', true);
      final pc = PlaylistCrates(cat, serato: () => SeratoLibrary(serato.path));
      final r = await pc.importLink(
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        online,
        secrets,
      );
      expect(online.asked.single, 'video:dQw4w9WgXcQ');
      expect(r.total, 3); // "ID - ID" is left out
      expect(r.matchedIds, hasLength(1));
      expect(CratesService(cat).get(r.crateId).name, 'Sunday Session Mix 2026');
    });

    test('a Spotify playlist becomes a crate and a Serato crate; missing songs fill in later', () async {
      SettingsService(cat, secrets)
        ..setSecret('spotify', 'id:secret')
        ..setService('spotify', true);
      final pc = PlaylistCrates(cat, serato: () => SeratoLibrary(serato.path));
      final r = await pc.importLink(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        online,
        secrets,
      );
      expect(online.asked.single, contains('id:secret'));
      expect(r.total, 2);
      expect(r.matchedIds, hasLength(1));
      expect(r.missing.single.title, 'Not Owned');
      expect(r.serato, contains('Playlists › Sunday Warm-up'));
      final crate = CratesService(cat).get(r.crateId);
      expect(crate.name, 'Sunday Warm-up');
      expect(CratesService(cat).count(r.crateId), 1);
      final sc = SeratoLibrary(serato.path).crate('Playlists%%Sunday Warm-up');
      expect(sc, isNotNull);
      expect(sc!.paths, hasLength(1));

      // importing again updates the same crates
      online.extra = true;
      final again = await pc.importLink(
        'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M',
        online,
        secrets,
      );
      expect(again.crateId, r.crateId);
      expect(again.missing, hasLength(2));
      expect(pc.list(), hasLength(1));
      expect(pc.list().single.missing, 2);

      // rematchAll touches only playlists still missing songs, offline
      final before = online.asked.length;
      final done = await pc.rematchAll();
      expect(done, hasLength(1));
      expect(online.asked.length, before);

      // forgetting the link keeps its crate
      pc.forget(r.linkId);
      expect(pc.list(), isEmpty);
      expect(CratesService(cat).get(r.crateId).name, 'Sunday Warm-up');
    });

    test('a YouTube Music playlist with video titles', () async {
      SettingsService(cat, secrets)
        ..setSecret('youtube', 'yt-key')
        ..setService('youtube', true);
      final r = await PlaylistCrates(cat).importLink(
        'https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI',
        online,
        secrets,
      );
      expect(r.matchedIds, hasLength(1));
      expect(r.serato, isNull);
    });
  });
}
