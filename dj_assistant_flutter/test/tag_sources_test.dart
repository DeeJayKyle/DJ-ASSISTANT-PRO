import 'dart:async';
import 'dart:convert';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/cloud_cache.dart';
import 'package:dj_assistant/core/genres.dart';
import 'package:dj_assistant/core/settings.dart';
import 'package:dj_assistant/core/suggestions.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/online/youtube_music.dart';
import 'package:dj_assistant/services/cloud/cloud_crew.dart';
import 'package:dj_assistant/services/cloud/tag_match.dart';
import 'package:dj_assistant/services/cloud/tag_race.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'library_test.dart' show addTrack;

/// Gemini's answer shape; [grounded] when it really searched Google.
Map<String, Object?> geminiAnswer(String text, {bool grounded = true}) => {
  'candidates': [
    {
      'content': {
        'parts': [
          {'text': text},
        ],
      },
      if (grounded)
        'groundingMetadata': {
          'webSearchQueries': ['joshua baraka yoyo'],
          'groundingChunks': [
            {
              'web': {'uri': 'https://x'},
            },
          ],
        },
    },
  ],
};

Map<String, Object?> _run(String text, [String? page]) => {
  'text': text,
  if (page != null)
    'navigationEndpoint': {
      'browseEndpoint': {'browseId': page},
    },
};

/// One row of a YouTube Music search page.
Map<String, Object?> ytRow(
  String title,
  List<Map<String, Object?>> details, {
  String id = 'v1',
  String type = 'MUSIC_VIDEO_TYPE_ATV',
}) => {
  'musicResponsiveListItemRenderer': {
    'thumbnail': {
      'musicThumbnailRenderer': {
        'thumbnail': {
          'thumbnails': [
            {'url': 'https://lh3/abc=w60-h60-l90-rj', 'width': 60},
            {'url': 'https://lh3/abc=w120-h120-l90-rj', 'width': 120},
          ],
        },
      },
    },
    'overlay': {
      'musicItemThumbnailOverlayRenderer': {
        'content': {
          'musicPlayButtonRenderer': {
            'playNavigationEndpoint': {
              'watchEndpoint': {
                'videoId': id,
                'watchEndpointMusicSupportedConfigs': {
                  'watchEndpointMusicConfig': {'musicVideoType': type},
                },
              },
            },
          },
        },
      },
    },
    'flexColumns': [
      for (final runs in [
        [_run(title)],
        details,
      ])
        {
          'musicResponsiveListItemFlexColumnRenderer': {
            'text': {'runs': runs},
          },
        },
    ],
  },
};

Map<String, Object?> ytPage(List<Object?> rows) => {
  'contents': {
    'tabbedSearchResultsRenderer': {
      'tabs': [
        {
          'tabRenderer': {
            'content': {
              'sectionListRenderer': {
                'contents': [
                  {
                    'musicShelfRenderer': {'contents': rows},
                  },
                ],
              },
            },
          },
        },
      ],
    },
  },
};

/// Sources scripted in memory.
class FakeSources extends Online {
  List<YtItem> songs = const [], videos = const [];
  Map<String, YtVideoInfo> info = const {};
  int? albumYear;
  GoogleTrack? google, googleDeep;
  Object? googleFails, youtubeFails;
  Completer<void>? googleGate, songsGate, videosGate;
  final calls = <String>[];
  var running = 0, peak = 0;

  @override
  Future<List<YtItem>> ytmusicSongs(String query) async {
    calls.add('ytmusic');
    await songsGate?.future;
    if (youtubeFails != null) throw youtubeFails!;
    return songs;
  }

  @override
  Future<List<YtItem>> ytmusicVideos(String query) async {
    calls.add('ytvideos');
    await videosGate?.future;
    if (youtubeFails != null) throw youtubeFails!;
    return videos;
  }

  @override
  Future<int?> ytmusicAlbumYear(String albumId) async => albumYear;

  @override
  Future<YtVideoInfo> ytmusicVideo(String videoId) async =>
      info[videoId] ?? const YtVideoInfo();

  @override
  Future<GoogleTrack?> googleTrack(
    String k,
    String a,
    String t, {
    String? fileName,
  }) async {
    if (fileName != null) {
      calls.add('google deep');
      if (googleFails != null) throw googleFails!;
      return googleDeep;
    }
    calls.add('google');
    running++;
    if (running > peak) peak = running;
    await (googleGate?.future ??
        Future<void>.delayed(const Duration(milliseconds: 5)));
    running--;
    if (googleFails != null) throw googleFails!;
    return google;
  }
}

TagRace race(
  FakeSources o, {
  List<TagSource> on = tagSources,
  SourceCache? cache,
}) => TagRace(o, sources: on, secret: (_) => 'key', cache: cache);

const _fisher = YtItem(
  title: 'Losing It',
  artists: ['FISHER'],
  videoId: 's1',
  videoType: 'MUSIC_VIDEO_TYPE_ATV',
  album: 'Losing It',
  albumId: 'MPREb_1',
  artworkUrl: 'https://lh3/abc=w1000-h1000-l90-rj',
);

void main() {
  group('genres', () {
    for (final (tags, genre) in [
      (['dnb', 'drum and bass', 'liquid'], 'Drum & Bass'),
      (['house', 'tech house'], 'Tech House'),
      (['best tech house 2024', 'tech house mix'], 'Tech House'),
      (['techno', 'minimal', 'techno'], 'Techno'),
      (['deep-house', 'deep_house', 'house music'], 'Deep House'),
      (['joshua baraka', 'afrobeats', 'afro pop', 'naija'], 'Afrobeats'),
      (['vlog', 'funny'], null),
      (['housewarming party'], null),
    ]) {
      test('$tags → $genre', () => expect(genreFromWords(tags), genre));
    }

    test('found genres are written the way the list writes them', () {
      expect(canonicalGenre('tech house'), 'Tech House');
      expect(canonicalGenre('Afrobeats / Afro-Pop'), 'Afrobeats');
      expect(canonicalGenre('kizomba'), 'Kizomba');
      expect(canonicalGenre('Pop'), 'Pop');
      expect(canonicalGenre('  '), isNull);
      expect(djGenres.toSet(), hasLength(djGenres.length));
      for (final g in genreAliases.values) {
        expect(djGenres, contains(g));
      }
    });
  });

  group('matching', () {
    test('similarity is the same as Python difflib', () {
      // values from difflib.SequenceMatcher(None, a, b).ratio()
      expect(similarity('abcd', 'bcde'), 0.75);
      expect(similarity('losing it', 'losing it'), 1);
      expect(similarity('leod', 'john lead'), closeTo(0.4615, 0.0001));
      expect(similarity('tiesto', 'tiesto feat x'), closeTo(0.6316, 0.0001));
      expect(similarity('', 'x'), 0);
    });

    test('a different artist with the same title is rejected', () {
      SourceRecord r(String a, String t) => SourceRecord(title: t, artist: a);
      expect(
        bestMatch([r('John Lead', 'Vortex')], 'Leod', 'Vortex').$1,
        isNull,
      );
      expect(
        bestMatch([r('Leon Seidel', 'Veiled Vortex')], 'Leod', 'Vortex').$1,
        isNull,
      );
      expect(
        bestMatch([r('Tiësto', 'Vortex')], 'Tiesto', 'Vortex').$1,
        isNotNull,
      );
      expect(bestMatch([r('LEOD', 'Vortex')], 'Leod', 'Vortex').$2, 1);
    });

    test('the own release comes before compilations and later editions', () {
      final (best, sure) = bestMatch(
        const [
          SourceRecord(title: 'X', artist: 'A', album: 'Top 100', year: 1999),
          SourceRecord(title: 'X', artist: 'A', album: 'X (2020)', year: 2020),
          SourceRecord(title: 'X', artist: 'A', album: 'X', year: 2015),
        ],
        'A',
        'X',
      );
      expect((best!.year, sure), (2015, 1));
    });

    for (final (artist, title, theirs, their, outArtist, outTitle) in [
      (
        'mall grab',
        'you thought',
        'Mall Grab',
        'You Thought',
        'Mall Grab',
        'You Thought',
      ),
      // never drops an artist
      (
        'Duty Paid & Groove Decapitation',
        'X',
        'Duty Paid',
        'X',
        'Duty Paid & Groove Decapitation',
        'X',
      ),
      (
        'Fisher',
        'Losing It',
        'FISHER',
        'Losing It (Extended Mix)',
        'FISHER',
        'Losing It',
      ),
      // never drops a subtitle
      (
        'Avicii',
        'Calling (Lose My Mind)',
        'Avicii',
        'Calling',
        'Avicii',
        'Calling (Lose My Mind)',
      ),
      // never drops the mix or the guest
      (
        'fisher',
        'losing it (extended mix)',
        'FISHER',
        'Losing It',
        'FISHER',
        'Losing It (extended mix)',
      ),
      (
        'Black Coffee',
        'drive (feat. David Guetta)',
        'Black Coffee',
        'Drive',
        'Black Coffee',
        'Drive (feat. David Guetta)',
      ),
    ]) {
      test('safe corrections: $artist – $title', () {
        String a(double c) => correctedArtist(artist, theirs, c) ?? artist;
        String t(double c) => correctedTitle(title, their, c) ?? title;
        expect((a(1), t(1)), (outArtist, outTitle));
        // not sure: what is there stays
        expect((a(0.7), t(0.7)), (artist, title));
      });
    }
  });

  group('Google Search', () {
    HttpOnline web(
      Object? answer, {
      int status = 200,
      void Function(http.Request)? see,
    }) => HttpOnline(
      client: MockClient((r) async {
        see?.call(r);
        return http.Response.bytes(utf8.encode(jsonEncode(answer)), status);
      }),
    );

    test('reads genre, year, artist and title from a real search', () async {
      late http.Request sent;
      final r = await web(
        geminiAnswer(
          'Here you go:\n```json\n{"found": true, "artist": "Joshua Baraka", '
          '"title": "YoYo", "genre": "Afrobeats", "year": "2026"}\n```',
        ),
        see: (r) => sent = r,
      ).googleTrack('secret', 'joshua baraka', 'yoyo');
      expect(
        (r!.artist, r.title, r.genre, r.year),
        ('Joshua Baraka', 'YoYo', 'Afrobeats', 2026),
      );
      expect((jsonDecode(sent.body) as Map)['tools'], [
        {'google_search': <String, Object?>{}},
      ]);
      expect(sent.headers['x-goog-api-key'], 'secret');
      expect('${sent.url}', isNot(contains('secret')));
    });

    test('answers without a search, or not found, are ignored', () async {
      const yes =
          '{"found": true, "artist": "A", "title": "B", "genre": "House", "year": "2020"}';
      expect(
        await web(geminiAnswer(yes, grounded: false))
            .googleTrack('k', 'A', 'B'),
        isNull,
      );
      expect(
        await web(geminiAnswer('{"found": false}')).googleTrack('k', 'A', 'B'),
        isNull,
      );
      expect(
        await web(geminiAnswer('not json {')).googleTrack('k', 'A', 'B'),
        isNull,
      );
    });

    test('a used-up quota or a refused key stops Google for the run', () async {
      for (final status in [429, 400, 403]) {
        await expectLater(
          web({
            'error': {'message': 'no'},
          }, status: status).googleTrack('k', 'A', 'B'),
          throwsA(isA<SourceDownException>()),
        );
      }
      await expectLater(
        web({}, status: 500).googleTrack('k', 'A', 'B'),
        throwsA(
          isA<OnlineException>().having(
            (e) => e is SourceDownException,
            'stops the run',
            isFalse,
          ),
        ),
      );
    });
  });

  group('YouTube Music requests', () {
    test('a songs search sends only the query and reads the rows', () async {
      late http.Request sent;
      final o = HttpOnline(
        client: MockClient((r) async {
          sent = r;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(
                ytPage([
                  ytRow('Losing It', [
                    _run('FISHER', 'UCx'),
                    _run(' • '),
                    _run('Losing It', 'MPREb_1'),
                    _run(' • '),
                    _run('4:08'),
                  ]),
                ]),
              ),
            ),
            200,
          );
        }),
      );
      final s = (await o.ytmusicSongs('Fisher Losing It')).single;
      expect(
        (s.title, s.artists.single, s.album, s.albumId, s.year),
        ('Losing It', 'FISHER', 'Losing It', 'MPREb_1', null),
      );
      expect(s.artworkUrl, 'https://lh3/abc=w1000-h1000-l90-rj');
      expect(sent.url.host, 'music.youtube.com');
      final body = jsonDecode(sent.body) as Map;
      expect(body['query'], 'Fisher Losing It');
      expect(body['params'], ytSongsFilter);
      expect(body.keys.toSet(), {'context', 'query', 'params'});
    });

    test('album page year, video tags and dates', () {
      expect(
        parseYtAlbumYear({
          'contents': {
            'x': [
              {
                'musicResponsiveHeaderRenderer': {
                  'subtitle': {
                    'runs': [_run('Single'), _run(' • '), _run('2018')],
                  },
                },
              },
            ],
          },
        }),
        2018,
      );
      final v = parseYtVideo({
        'videoDetails': {'shortDescription': 'x\nReleased on: 2016-05-07'},
        'microformat': {
          'microformatDataRenderer': {
            'tags': ['techno'],
            'publishDate': '2019-01-01T00:00:00-07:00',
          },
        },
      });
      expect(v.tags, ['techno']);
      expect((v.released, v.published), (2016, 2019));
    });

    test('an answer of another shape gives no results, not an error', () {
      expect(parseYtSearch({'contents': 3}), isEmpty);
      expect(parseYtSearch(null), isEmpty);
      expect(parseYtAlbumYear([]), isNull);
      expect(parseYtVideo('x').tags, isEmpty);
    });

    test('a refusal stops YouTube for the run', () async {
      final o = HttpOnline(
        client: MockClient((r) async => http.Response('Sorry', 403)),
      );
      await expectLater(
        o.ytmusicSongs('x'),
        throwsA(isA<SourceDownException>()),
      );
    });

    test('images: https only, size-capped', () async {
      final online = HttpOnline(
        client: MockClient(
          (r) async => http.Response.bytes(List.filled(10, 1), 200),
        ),
      );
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
  });

  group('each source', () {
    test('YouTube Music: album, year and cover, never a genre', () async {
      final o = FakeSources()
        ..songs = [_fisher]
        ..albumYear = 2018;
      final r = await race(
        o,
        on: [ytMusicSource],
      ).lookup('Fisher', 'Losing It');
      expect(r.values, {
        'year': '2018',
        'album': 'Losing It',
        'artist': 'FISHER',
      });
      expect(r.artworkUrl, _fisher.artworkUrl);
      expect(r.winner, 'YouTube Music');
    });

    test('YouTube: genre from tags; uploads give no names or year', () async {
      final o = FakeSources()
        ..videos = const [
          YtItem(
            title: 'Ben Klock - Subzero',
            artists: ['Save Techno'],
            videoId: 'u1',
            videoType: 'MUSIC_VIDEO_TYPE_UGC',
          ),
          YtItem(
            title: 'Funny cat',
            artists: ['x'],
            videoId: 'u2',
            videoType: 'MUSIC_VIDEO_TYPE_UGC',
          ),
        ]
        ..info = {
          'u1': const YtVideoInfo(
            tags: ['ben klock', 'subzero', 'techno', 'vinyl', 'techno'],
            published: 2016,
          ),
        };
      final r = await race(
        o,
        on: [ytVideoSource],
      ).lookup('ben klock', 'subzero');
      expect(r.values, {'genre': 'Techno'});
    });

    test('YouTube: an official video gives names and year', () async {
      final o = FakeSources()
        ..videos = const [
          YtItem(
            title: 'Losing It (Official Video)',
            artists: ['FISHER'],
            videoId: 'o1',
            videoType: 'MUSIC_VIDEO_TYPE_OMV',
          ),
          YtItem(
            title: 'Fisher - Losing It',
            artists: ['fan'],
            videoId: 'u1',
            videoType: 'MUSIC_VIDEO_TYPE_UGC',
          ),
        ]
        ..info = {
          'o1': const YtVideoInfo(tags: ['FISHER'], published: 2018),
          'u1': const YtVideoInfo(tags: ['tech house', 'fisher']),
        };
      final r = await race(
        o,
        on: [ytVideoSource],
      ).lookup('Fisher', 'Losing It');
      // the genre is from another video of the same track
      expect(r.values, {
        'genre': 'Tech House',
        'year': '2018',
        'artist': 'FISHER',
      });
      expect(r.artworkUrl, isNull, reason: 'a video frame is not a cover');
    });
  });

  group('the race', () {
    GoogleTrack google(String genre) => GoogleTrack(
      title: 'Losing It',
      artist: 'Fisher',
      genre: genre,
      year: 2018,
    );

    test('the first with genre and year wins; gaps come from others', () async {
      final o = FakeSources()
        ..songs = [_fisher]
        ..albumYear = 2018
        ..google = google('House')
        ..googleGate = Completer()
        ..videosGate = Completer()
        ..videos = const [
          YtItem(
            title: 'Losing It',
            artists: ['FISHER'],
            videoId: 'o1',
            videoType: 'MUSIC_VIDEO_TYPE_OMV',
          ),
        ]
        ..info = {
          'o1': const YtVideoInfo(tags: ['tech house'], published: 2018),
        };
      final t = race(o);
      final f = t.lookup('Fisher', 'Losing It');
      await pumpEventQueue(); // YouTube Music answers first, without a genre
      o.videosGate!.complete();
      final r = await f; // Google is not waited for
      expect((r.winner, r.values['genre']), ('YouTube', 'Tech House'));
      expect(r.from['genre'], 'YouTube');
      expect(r.from['album'], 'YouTube Music');
      expect(r.artworkUrl, _fisher.artworkUrl);
      expect(t.stats['ytvideos']!.won, 1);
      o.googleGate!.complete();
    });

    test('Google alone is enough, unless the album is missing', () async {
      final o = FakeSources()
        ..google = google('Tech House')
        ..songs = [_fisher]
        ..songsGate = Completer()
        ..videosGate = Completer();
      final r = await race(o).lookup('Fisher', 'Losing It');
      expect((r.winner, r.values['album']), ('Google Search', null));
      var done = false;
      final f = race(o)
          .lookup('Fisher', 'Losing It', wantAlbum: true)
          .then((r) {
            done = true;
            return r;
          });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(done, isFalse);
      o.songsGate!.complete();
      expect((await f).values['album'], 'Losing It');
    });

    test(
      'nobody has both: the first with a tag, filled from the rest',
      () async {
        final o = FakeSources()
          ..google = const GoogleTrack(
            title: 'Losing It',
            artist: 'Fisher',
            genre: 'Tech House',
          )
          ..songs = [_fisher]
          ..albumYear = 2018;
        final r = await race(o).lookup('Fisher', 'Losing It');
        expect((r.values['genre'], r.values['year']), ('Tech House', '2018'));
      },
    );

    test('Google runs four at a time, each song once', () async {
      final o = FakeSources();
      final cat = Catalogue.inMemory();
      addTearDown(cat.close);
      final t = race(o, on: [googleSource], cache: SourceCache(cat));
      await t.all(
        [for (var i = 0; i < 8; i++) 'T$i'],
        () async => false,
        (x) async => t.lookup('A', x),
      );
      expect(o.peak, 4);
      // each was searched a second time, thoroughly, as nothing was found
      expect(o.calls.where((c) => c == 'google'), hasLength(8));
      expect(o.calls.where((c) => c == 'google deep'), hasLength(8));
      await t.lookup('A', 'T3'); // "not found" is remembered too
      expect(o.calls, hasLength(16));
      expect(t.stats['google_search']!.cached, 2);
    });

    test(
      'a source that refuses is not asked again; nothing is cached',
      () async {
        final o = FakeSources()
          ..googleFails = SourceDownException('quota')
          ..youtubeFails = OnlineException('offline');
        final cat = Catalogue.inMemory();
        addTearDown(cat.close);
        final t = race(o, cache: SourceCache(cat));
        for (var i = 0; i < 6; i++) {
          final r = await t.lookup('A', 'T$i');
          expect((r.winner, r.lookedUp), (null, false));
        }
        expect(o.calls.where((c) => c == 'google'), hasLength(1));
        expect(o.calls.where((c) => c == 'ytmusic'), hasLength(3));
        expect(t.stopped.keys.toSet(), {
          'google_search',
          'ytmusic',
          'ytvideos',
        });
        expect(cat.db.select('SELECT 1 FROM metadata_lookup_cache'), isEmpty);
      },
    );

    test('what YouTube cannot fix is forced through Google', () async {
      final o = FakeSources()
        ..songs =
            [_fisher] // no genre, no year
        ..googleDeep = const GoogleTrack(
          title: 'Losing It',
          artist: 'FISHER',
          genre: 'Tech House',
          year: 2018,
        );
      final r = await race(o)
          .lookup('Fisher', 'Losing It', fileName: 'Fisher - Losing It');
      expect(o.calls.last, 'google deep');
      expect((r.values['genre'], r.values['year']), ('Tech House', '2018'));
      expect(r.from['genre'], 'Google Search');
      // nothing missing: no second search
      o
        ..calls.clear()
        ..google = google('House');
      await race(o).lookup('Fisher', 'Losing It', wantAlbum: true);
      expect(o.calls, isNot(contains('google deep')));
    });

    test('the forced answer must be this song, by tags or file name', () async {
      final o = FakeSources()
        ..googleDeep = const GoogleTrack(
          title: 'Losing It',
          artist: 'Fisher',
          genre: 'Tech House',
          year: 2018,
        );
      final t = race(o, on: [googleSource]);
      final byName = await t.lookup(
        '',
        'track 7',
        fileName: '07_fisher-losing_it-128',
      );
      expect(byName.values['genre'], 'Tech House');
      final other = await t.lookup('Bob', 'Sun', fileName: 'Bob - Sun');
      expect(other.winner, isNull);
      expect(other.lookedUp, isTrue);
    });

    test('Google out of quota: the track is tried again next run', () async {
      final o = FakeSources()
        ..songs = [_fisher]
        ..googleFails = SourceDownException('quota');
      final r = await race(o).lookup('Fisher', 'Losing It');
      expect(r.values['album'], 'Losing It');
      expect(r.lookedUp, isFalse);
    });

    test('statistics add up over runs', () async {
      final cat = Catalogue.inMemory();
      addTearDown(cat.close);
      for (var i = 0; i < 2; i++) {
        final o = FakeSources()..google = google('House');
        final t = race(o, on: [googleSource]);
        await t.lookup('Fisher', 'Losing It');
        t.close(cat);
      }
      final s = tagSourceTotals(cat)['google_search']!;
      expect((s.asked, s.answered, s.matched, s.won), (2, 2, 2, 2));
      expect(s.averageSeconds, isNotNull);
    });
  });

  group('applying', () {
    late Catalogue c;
    setUp(() => c = Catalogue.inMemory());
    tearDown(() => c.close());

    const found = RaceResult(
      winner: 'Google Search',
      values: {
        'genre': 'Tech House',
        'year': '2018',
        'artist': 'FISHER',
        'album': 'Losing It',
      },
      from: {
        'genre': 'Google Search',
        'year': 'Google Search',
        'artist': 'Google Search',
        'album': 'YouTube Music',
      },
      confidence: 1,
      asked: 3,
    );
    Map<String, Object?> now(int id) => {
      for (final f in ['genre', 'year', 'artist', 'album'])
        f: c.db.select(
          'SELECT COALESCE(u.$f, t.$f) AS v FROM tracks t '
          'LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
          [id],
        ).first['v'],
    };

    test('genre and year are replaced, albums only filled; undoable', () {
      final id = addTrack(
        c,
        'a.mp3',
        artist: 'Fisher',
        title: 'Losing It',
        genre: 'Dance',
      );
      c.db.execute(
        'INSERT INTO track_user(track_id, album, updated_at) VALUES (?,?,0)',
        [id, 'My Album'],
      );
      expect(applyRace(c, id, found, ApplyMode.confident), 3);
      expect(now(id), {
        'genre': 'Tech House',
        'year': 2018,
        'artist': 'FISHER', // capitals alone count
        'album': 'My Album',
      });
      final svc = SuggestionsService(c);
      expect(svc.undoAuto().$1, 3);
      expect(now(id)['genre'], 'Dance');
      // what the DJ undid is not done again by itself
      expect(applyRace(c, id, found, ApplyMode.confident), 0);
      expect(now(id)['genre'], 'Dance');
    });

    test("the artist's usual genre fills an empty genre only", () {
      const usual = RaceResult(
        winner: 'Google Search',
        values: {'genre': 'Techno'},
        from: {'genre': 'Google Search'},
        fillOnly: {'genre'},
        asked: 1,
      );
      final full = addTrack(c, 'a.mp3', genre: 'House');
      final empty = addTrack(c, 'b.mp3');
      expect(applyRace(c, full, usual, ApplyMode.confident), 0);
      expect(applyRace(c, empty, usual, ApplyMode.confident), 1);
      expect(now(empty)['genre'], 'Techno');
    });

    test('Review first applies nothing', () {
      final id = addTrack(c, 'a.mp3', artist: 'Fisher', title: 'Losing It');
      expect(applyRace(c, id, found, ApplyMode.review), 0);
      expect(
        SuggestionsService(c).list(status: 'pending', trackId: id),
        hasLength(4),
      );
    });

    test('old songs wait until the DJ agrees; new ones are looked up', () {
      final settings = SettingsService(c, MemorySecrets());
      final old = addTrack(c, 'old.mp3');
      c.db.execute('UPDATE tracks SET first_seen_at=1 WHERE id=?', [old]);
      settings.setService('ytmusic', true);
      final fresh = addTrack(c, 'new.mp3');
      c.db.execute('UPDATE tracks SET first_seen_at=? WHERE id=?', [
        nowMs() + 1000,
        fresh,
      ]);
      expect(metadataScope(c, 'new', [old, fresh]), [fresh]);
      expect(metadataScope(c, 'all', [old, fresh]), [old, fresh]);
      c.setSetting(wholeLibraryOk, '1');
      expect(metadataScope(c, 'new', [old, fresh]), [old, fresh]);
    });

    test('the estimate counts songs, not copies', () {
      final secrets = MemorySecrets()..set('gemini', 'k');
      SettingsService(c, secrets)
        ..setService('google_search', true)
        ..setService('ytmusic', true);
      addTrack(c, 'a.mp3', artist: 'A', title: 'X');
      addTrack(c, 'b.mp3', artist: 'A', title: 'X');
      addTrack(c, 'c.mp3', artist: 'A', title: 'Y');
      final e = estimateRace(c, secrets, 'new', null);
      expect((e.tracks, e.googleSearches), (3, 2));
    });

    test('Google Search needs the Gemini key', () {
      final secrets = MemorySecrets();
      SettingsService(c, secrets).setService('google_search', true);
      expect(TagRace.activeSources(c, secrets), isEmpty);
      secrets.set('gemini', 'k');
      expect(TagRace.activeSources(c, secrets), [googleSource]);
    });

    test('retired services lose their switches and keys, once', () {
      final secrets = MemorySecrets()..set('discogs', 'tok');
      c.setSetting('svc_discogs', '1');
      forgetRetiredServices(c, secrets);
      expect(secrets.get('discogs'), isNull);
      expect(c.getSetting('svc_discogs'), isNull);
    });
  });
}
