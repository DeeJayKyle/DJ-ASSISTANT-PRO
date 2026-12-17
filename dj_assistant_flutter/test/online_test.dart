import 'dart:io';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/library.dart';
import 'package:dj_assistant/core/library_edit.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/core/settings.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/online/parsers.dart';
import 'package:dj_assistant/services/cloud/online_metadata_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

String _t(String title) => title.split(' (').first;

/// The scripted services of 1.x `tests/v1.rs` (`FakeOnline`).
/// [FakeOnline] that records which services were asked; it knows nothing
/// about "Nobody" on Deezer.
class CountingOnline extends FakeOnline {
  final calls = <String>[];

  @override
  Future<List<MbRecording>> musicbrainzRecordings(String artist, String title) {
    calls.add('musicbrainz');
    return super.musicbrainzRecordings(artist, title);
  }

  @override
  Future<List<CatalogMatch>> deezerLookup(String artist, String title) async {
    calls.add('deezer');
    return artist == 'Nobody' ? [] : super.deezerLookup(artist, title);
  }

  @override
  Future<List<CatalogMatch>> getSongBpmLookup(
    String key,
    String artist,
    String title,
  ) {
    calls.add('getsongbpm');
    return super.getSongBpmLookup(key, artist, title);
  }
}

class FakeOnline extends Online {
  @override
  Future<List<MbRecording>> musicbrainzRecordings(
    String artist,
    String title,
  ) async => [
    MbRecording(
      mbid: 'mbid-1',
      title: _t(title),
      artist: artist,
      score: 100,
      firstReleaseDate: '2015-06-01',
      releaseTitle: 'Coastline',
      label: 'Harbour Records',
      tags: ['afrobeats'],
      lengthMs: 2000,
    ),
  ];

  @override
  Future<List<CatalogMatch>> deezerLookup(String artist, String title) async =>
      [
        CatalogMatch(
          source: 'Deezer',
          title: _t(title),
          artist: artist,
          album: 'Coastline',
          durationMs: 2000,
          bpm: 122,
          releaseDate: '2014-03-04',
          genres: ['Amapiano'],
          label: 'Harbour Records',
        ),
      ];

  @override
  Future<List<CatalogMatch>> getSongBpmLookup(
    String key,
    String artist,
    String title,
  ) async {
    expect(key, 'gsb-key');
    return [
      CatalogMatch(
        source: 'GetSongBPM',
        title: _t(title),
        artist: artist,
        bpm: 122,
        key: '8A',
      ),
    ];
  }

  @override
  Future<CatalogMatch?> lastfmTrack(
    String key,
    String artist,
    String title,
  ) async =>
      throw OnlineException('Last.fm: too many requests, try again later');
}

void main() {
  late Directory music;
  late Catalogue cat;
  late String dbPath;
  setUp(() async {
    music = copyLibrary();
    dbPath = p.join(music.parent.path, 'catalogue.sqlite3');
    cat = Catalogue.open(dbPath);
    RootsService(cat).add(music.path);
  });
  tearDown(() {
    cat.close();
    music.parent.deleteSync(recursive: true);
  });

  int idOf(String f) =>
      cat.db.select('SELECT id FROM tracks WHERE file_name=?', [f]).first['id']
          as int;

  test('the Librarian asks every enabled service at once', () async {
    await runScan(cat);
    final secrets = MemorySecrets();
    final settings = SettingsService(cat, secrets);
    for (final s in ['musicbrainz', 'deezer', 'getsongbpm', 'lastfm']) {
      if (s == 'getsongbpm') settings.setSecret(s, 'gsb-key');
      if (s == 'lastfm') settings.setSecret(s, 'lfm-key');
      settings.setService(s, true);
    }
    final lib = OnlineMetadataService.forCatalogue(cat, FakeOnline(), secrets);
    final lookups = OnlineMetadataService(
      lib.online,
      secrets,
      enabled: lib.enabled,
      retries: 1,
      baseDelay: const Duration(milliseconds: 1),
    )..whenNeeded = false;
    expect(lookups.enabled, {'musicbrainz', 'deezer', 'getsongbpm', 'lastfm'});
    final r = await lookups.lookup('Lagos Lights', 'Sunrise Groove');
    expect(
      [for (final c in r.candidates) c.provider],
      ['MusicBrainz', 'Deezer', 'GetSongBPM'],
    );
    expect(r.candidates.first.year, 2015);
    expect(r.candidates[2].camelotKey, '8A');
    // Last.fm was rate limited on every try: reported, others kept
    expect(r.errors['lastfm'], contains('too many requests'));
  });

  test('the Librarian asks the slow services only when needed, once', () async {
    await runScan(cat);
    final secrets = MemorySecrets();
    final settings = SettingsService(cat, secrets);
    for (final s in ['musicbrainz', 'deezer', 'getsongbpm']) {
      if (s == 'getsongbpm') settings.setSecret(s, 'gsb-key');
      settings.setService(s, true);
    }
    final online = CountingOnline();
    final lookups = OnlineMetadataService(
      online,
      secrets,
      enabled: {'musicbrainz', 'deezer', 'getsongbpm'},
      retries: 1,
      baseDelay: const Duration(milliseconds: 1),
    )..cache = LookupCache(cat);
    // Deezer settles year, album and label: no MusicBrainz; BPM and key
    // are known: no GetSongBPM
    final r = await lookups.lookup(
      'Lagos Lights',
      'Sunrise Groove',
      needBpmKey: false,
    );
    expect([for (final c in r.candidates) c.provider], ['Deezer']);
    expect(online.calls, ['deezer']);
    // asked again (a copy, a re-run): answered from the catalogue
    final again = await lookups.lookup('LAGOS LIGHTS', 'Sunrise Groove');
    expect(again.cached, isTrue);
    expect(again.candidates.single.album, r.candidates.single.album);
    expect(online.calls, ['deezer']);
    // Deezer finds nothing: MusicBrainz and GetSongBPM fill in
    online.calls.clear();
    await lookups.lookup('Nobody', 'Unknown Song');
    expect(online.calls.toSet(), {'deezer', 'getsongbpm', 'musicbrainz'});
  });

  test('settled without MusicBrainz needs one year, an album and a label', () {
    const a = MetadataCandidate(
      provider: 'Deezer',
      title: 't',
      artist: 'a',
      album: 'X',
      label: 'L',
      year: 2015,
    );
    expect(settledWithoutMusicBrainz([a]), isTrue);
    expect(
      settledWithoutMusicBrainz([
        a,
        const MetadataCandidate(
          provider: 'Last.fm',
          title: 't',
          artist: 'a',
          year: 2019,
        ),
      ]),
      isFalse,
    );
    expect(settledWithoutMusicBrainz(const []), isFalse);
  });

  test('a keyed service without its key is not asked', () {
    final secrets = MemorySecrets();
    SettingsService(cat, secrets).setService('lastfm', true);
    final lib = OnlineMetadataService.forCatalogue(cat, FakeOnline(), secrets);
    expect(lib.enabled, isEmpty);
  });

  test('Deezer stays on for catalogues that had "catalogs" on', () {
    cat.setSetting('svc_catalogs', '1');
    expect(serviceEnabled(cat, 'deezer'), isTrue);
    cat.setSetting('svc_deezer', '0');
    expect(serviceEnabled(cat, 'deezer'), isFalse);
  });

  group('parsers (1.x dj-online tests)', () {
    test('Deezer', () {
      final d = parseDeezer(
        {
          'id': 3135556,
          'title': 'Harder, Better, Faster, Stronger',
          'duration': 224,
          'bpm': 123.4,
          'release_date': '2001-03-07',
          'isrc': 'GBDUW0000059',
          'artist': {'name': 'Daft Punk'},
          'album': {'id': 302127, 'title': 'Discovery'},
        },
        {
          'genres': {
            'data': [
              {'name': 'Electro'},
              {'name': 'Dance'},
            ],
          },
          'label': 'Parlophone (France)',
          'release_date': '2001-03-07',
        },
      )!;
      expect((d.source, d.bpm, d.durationMs), ('Deezer', 123.4, 224000));
      expect(d.genres, ['Electro', 'Dance']);
      expect(d.label, 'Parlophone (France)');
      expect(d.releaseDate, '2001-03-07');
      final none = parseDeezer({
        'title': 'x',
        'artist': {'name': 'y'},
        'bpm': 0,
        'release_date': '0000-00-00',
      }, null)!;
      expect((none.bpm, none.releaseDate), (null, null));
    });

    test('GetSongBPM and Last.fm', () {
      final g = parseGetSongBpm({
        'search': [
          {
            'id': 'x',
            'title': 'Sunrise Groove',
            'artist': {'name': 'Lagos Lights'},
            'tempo': '122',
            'key_of': 'Am',
            'camelot': '8A',
            'album': {'title': 'Coastline', 'year': 2014},
          },
        ],
      });
      expect(
        (g.single.bpm, g.single.key, g.single.releaseDate),
        (122.0, '8A', '2014'),
      );
      final l = parseLastFmTrack({
        'track': {
          'name': 'Sunrise Groove',
          'duration': '200000',
          'artist': {'name': 'Lagos Lights'},
          'album': {'title': 'Coastline'},
          'toptags': {
            'tag': [
              {'name': 'amapiano'},
              {'name': 'chill'},
            ],
          },
        },
      })!;
      expect(l.genres, ['Amapiano', 'Chill']);
      expect(l.durationMs, 200000);
      expect(
        parseLastFmSimilar({
          'similartracks': {
            'track': [
              {
                'name': 'Other',
                'match': 0.8,
                'artist': {'name': 'Someone'},
              },
            ],
          },
        }),
        [('Someone', 'Other', 0.8)],
      );
    });
  });

  group('HttpOnline', () {
    test('MusicBrainz is limited to one request a second', () async {
      final at = <DateTime>[];
      final o = HttpOnline(
        client: MockClient((req) async {
          at.add(DateTime.now());
          return http.Response('{"recordings":[]}', 200);
        }),
      );
      await o.musicbrainzRecordings('a', 'b');
      await o.musicbrainzRecordings('a', 'c');
      expect(
        at[1].difference(at[0]).inMilliseconds,
        greaterThanOrEqualTo(1000),
      );
    });

    test('GetSongBPM gets its key in a header, never in the URL', () async {
      late http.BaseRequest seen;
      final o = HttpOnline(
        client: MockClient((req) async {
          seen = req;
          return http.Response('{"search":[]}', 200);
        }),
      );
      await o.getSongBpmLookup('secret-key', 'Daft Punk', 'Aerodynamic');
      expect(seen.url.host, 'api.getsongbpm.com');
      expect(seen.url.toString(), isNot(contains('secret-key')));
      expect(seen.headers['X-API-KEY'], 'secret-key');
      expect(
        seen.url.queryParameters['lookup'],
        'song:Aerodynamic artist:Daft Punk',
      );
    });
  });

  test('library edits keep working alongside lookups', () async {
    await runScan(cat);
    final id = idOf('Lagos Lights - Sunrise Groove.mp3');
    LibraryService(cat).updateUserFields([id], {'year': 2001});
    expect(LibraryService(cat).row(id)!.year, 2001);
  });
}
