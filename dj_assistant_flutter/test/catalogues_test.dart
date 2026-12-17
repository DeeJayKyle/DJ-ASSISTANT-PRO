import 'dart:convert';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/online/parsers.dart';
import 'package:dj_assistant/services/cloud/online_metadata_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Apple's and Discogs' answers for "Black Coffee - Drive".
final _itunes = {
  'results': [
    {
      'trackName': 'Drive (feat. David Guetta & Delilah Montagu)',
      'artistName': 'Black Coffee, David Guetta & Delilah Montagu',
      'collectionName': 'Ibiza Festival Hits 2022 (DJ Mix)',
      'releaseDate': '2022-06-01T07:00:00Z',
      'primaryGenreName': 'Dance',
      'trackTimeMillis': 200000,
      'artworkUrl100': 'https://is1.mzstatic.com/a/100x100bb.jpg',
    },
    {
      'trackName': 'Drive (feat. David Guetta & Delilah Montagu)',
      'artistName': 'Black Coffee, David Guetta & Delilah Montagu',
      'collectionName': 'Subconsciously',
      'releaseDate': '2021-02-05T08:00:00Z',
      'primaryGenreName': 'House',
      'trackTimeMillis': 210000,
      'artworkUrl100': 'https://is1.mzstatic.com/b/100x100bb.jpg',
    },
    {
      'trackName': 'Drive',
      'artistName': 'Someone Else',
      'collectionName': 'Other',
    },
  ],
};

final _discogs = {
  'results': [
    {
      'title': 'Black Coffee (2) - Subconsciously',
      'year': '2021',
      'label': ['Soulistic Music', 'Ultra'],
      'genre': ['Electronic'],
      'style': ['Afro House', 'Deep House'],
      'cover_image': 'https://i.discogs.com/cover.jpg',
    },
    {
      'title': 'Various - Spacer',
      'cover_image': 'https://s.discogs.com/images/spacer.gif',
    },
  ],
};

void main() {
  test('iTunes: the original release first, cover enlarged', () async {
    final web = MockClient((r) async {
      expect(r.url.host, 'itunes.apple.com');
      expect(r.url.queryParameters['term'], 'Black Coffee Drive');
      expect(r.url.queryParameters['entity'], 'song');
      return http.Response(jsonEncode(_itunes), 200);
    });
    final m = await HttpOnline(client: web)
        .itunesLookup('Black Coffee', 'Drive');
    expect(m.first.album, 'Subconsciously');
    expect(m.first.releaseDate, startsWith('2021'));
    expect(m.first.artworkUrl, 'https://is1.mzstatic.com/b/600x600bb.jpg');
    // the DJ-mix compilation keeps no album name; another artist is left out
    expect(m.map((x) => x.album), ['Subconsciously', null]);
  });

  test('Discogs: token header, styles before genres, no spacer art', () async {
    final web = MockClient((r) async {
      expect(r.url.host, 'api.discogs.com');
      expect(r.headers['Authorization'], 'Discogs token=tok');
      expect(r.url.queryParameters['track'], 'Drive');
      return http.Response(jsonEncode(_discogs), 200);
    });
    final m = await HttpOnline(client: web)
        .discogsLookup('tok', 'Black Coffee', 'Drive');
    expect(m, hasLength(1));
    expect(m.single.artist, 'Black Coffee');
    expect(m.single.album, 'Subconsciously');
    expect(m.single.label, 'Soulistic Music');
    expect(m.single.genres, ['Afro House', 'Deep House']);
    expect(m.single.artworkUrl, 'https://i.discogs.com/cover.jpg');
    final bad = MockClient((r) async => http.Response('{}', 401));
    await expectLater(
      HttpOnline(client: bad).discogsLookup('x', 'a', 'b'),
      throwsA(isA<OnlineException>()),
    );
  });

  test('Deezer covers and compilation names', () {
    final d = parseDeezer({
      'title': 'Drive',
      'artist': {'name': 'Black Coffee'},
      'album': {'title': 'Subconsciously', 'cover_xl': 'https://e/x.jpg'},
    }, null)!;
    expect(d.artworkUrl, 'https://e/x.jpg');
    expect(isCompilationAlbum('Defected Ibiza (DJ Mix)'), isTrue);
    expect(isCompilationAlbum('Subconsciously'), isFalse);
  });

  test('images: https only, size-capped', () async {
    final web = MockClient(
      (r) async => http.Response.bytes(List.filled(10, 1), 200),
    );
    final online = HttpOnline(client: web);
    expect(await online.fetchBytes('https://x/y.jpg'), hasLength(10));
    await expectLater(
      online.fetchBytes('http://x/y.jpg'),
      throwsA(isA<OnlineException>()),
    );
    await expectLater(
      online.fetchBytes('https://x/y.jpg', maxBytes: 5),
      throwsA(isA<OnlineException>()),
    );
  });

  test('the Librarian asks iTunes and Discogs only when needed', () async {
    final cat = Catalogue.inMemory();
    addTearDown(cat.close);
    final asked = <String>[];
    final online = _Recorder(asked);
    final secrets = MemorySecrets()..set('discogs', 'tok');
    final lib = OnlineMetadataService(
      online,
      secrets,
      enabled: {'deezer', 'itunes', 'discogs', 'musicbrainz'},
      retries: 0,
    );
    // Deezer settles it: nothing else is asked
    final a = await lib.lookup('Known', 'Song');
    expect(asked, ['deezer']);
    expect(a.candidates.single.artworkUrl, 'https://d/cover.jpg');
    // Deezer finds nothing: iTunes and Discogs, which settle it, no MusicBrainz
    asked.clear();
    final b = await lib.lookup('Rare', 'Song');
    expect(asked.toSet(), {'deezer', 'itunes', 'discogs'});
    expect(b.candidates.map((c) => c.provider).toSet(), {'iTunes', 'Discogs'});
    // the cover survives the lookup cache
    final j = b.candidates.first.toJson();
    expect(MetadataCandidate.fromJson(j)!.artworkUrl, isNotNull);
  });
}

class _Recorder extends Online {
  _Recorder(this.asked);
  final List<String> asked;

  @override
  Future<List<CatalogMatch>> deezerLookup(String artist, String title) async {
    asked.add('deezer');
    return artist == 'Known'
        ? [
            CatalogMatch(
              source: 'Deezer',
              title: title,
              artist: artist,
              album: 'A',
              label: 'L',
              releaseDate: '2020-01-01',
              artworkUrl: 'https://d/cover.jpg',
            ),
          ]
        : [];
  }

  @override
  Future<List<CatalogMatch>> itunesLookup(String artist, String title) async {
    asked.add('itunes');
    return [
      CatalogMatch(
        source: 'iTunes',
        title: title,
        artist: artist,
        album: 'Album',
        releaseDate: '2019-01-01',
        artworkUrl: 'https://a/600x600bb.jpg',
      ),
    ];
  }

  @override
  Future<List<CatalogMatch>> discogsLookup(
    String token,
    String artist,
    String title,
  ) async {
    asked.add('discogs');
    return [
      CatalogMatch(
        source: 'Discogs',
        title: title,
        artist: artist,
        album: 'Album',
        releaseDate: '2019',
        label: 'Label',
      ),
    ];
  }

  @override
  Future<List<MbRecording>> musicbrainzRecordings(
    String artist,
    String title,
  ) async {
    asked.add('musicbrainz');
    return [];
  }
}
