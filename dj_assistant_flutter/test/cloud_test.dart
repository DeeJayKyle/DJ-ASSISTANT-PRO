import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dj_assistant/app/session.dart';
import 'package:dj_assistant/core/audio_sha.dart';
import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/cloud_cache.dart';
import 'package:dj_assistant/core/embeddings.dart';
import 'package:dj_assistant/core/jobs.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/services/cloud/audio_snippet_service.dart';
import 'package:dj_assistant/services/cloud/cloud_crew.dart';
import 'package:dj_assistant/services/cloud/discovery.dart';
import 'package:dj_assistant/services/cloud/gemini_cloud_service.dart';
import 'package:dj_assistant/services/cloud/online_metadata_service.dart';
import 'package:dj_assistant/ui/assistant_panel.dart'
    show rulesFromAction, trimHistory;
import 'package:dj_assistant/core/rules.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

/// Gemini as the crew sees it, scripted (runs inside the job's isolate).
class FakeGemini implements GeminiCloud {
  @override
  Future<CloudAnalysis> analyzeAudioSnippet(
    Uint8List opusBytes,
    String filenameHint, {
    int startSec = 30,
  }) async => CloudAnalysis(
    model: 'fake-flash',
    bpm: 122,
    halfOrDoubleBpm: 61,
    camelotKey: '8A',
    musicalKey: 'Am',
    energy: 7,
    primaryGenre: 'House',
    subgenre: 'Amapiano',
    moodTags: const ['warm'],
    introEndSec: 16,
    outroStartSec: 180,
    cues: const [SuggestedCue(32, 'Drop')],
  );

  @override
  Future<List<ReconcileVerdict>> reconcileMetadataBatch(
    List<TrackReconcileInput> batch,
  ) async => [
    for (final t in batch)
      ReconcileVerdict(
        trackId: t.trackId,
        genre: 'Amapiano',
        label: 'Harbour Records',
        year: 2014,
        confidence: 92,
        evidence: 'Deezer and MusicBrainz agree.',
      ),
  ];

  @override
  Future<Float32List> generateTrackEmbedding(
    Uint8List audioBytes,
    String metadataText, {
    String mimeType = 'audio/mpeg',
  }) async => normalized([audioBytes.length.toDouble(), 1, 0]);

  @override
  Future<AssistantReply> assistantChatAndActions(
    List<Map<String, Object?>> history,
    String message, {
    String libraryContext = '',
  }) async => const AssistantReply('ok', [], []);

  @override
  Future<List<(int?, int)>> verifyMatches(List<MatchQuestion> qs) async => [
    for (final q in qs) (q.candidates.firstOrNull?.$1, 80),
  ];
}

/// Snippets without ffmpeg: a few bytes per file (the same for copies).
class FakeSnippets implements SnippetSource {
  @override
  Future<AudioSnippet> snippet(
    String path, {
    int? durationMs,
    bool mp3 = false,
  }) async {
    final head = File(path).openSync()..setPositionSync(0);
    final b = head.readSync(64);
    head.closeSync();
    return AudioSnippet(
      opus: b,
      mp3: mp3 ? b : null,
      startSec: snippetStart(durationMs),
    );
  }
}

/// Deezer that knows every song, a little slowly, and counts its calls in
/// the job's isolate (reported through the crew's own report).
class SlowDeezer extends Online {
  @override
  Future<List<CatalogMatch>> deezerLookup(String artist, String title) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return [
      CatalogMatch(
        source: 'Deezer',
        title: title,
        artist: artist,
        album: 'Coastline',
        releaseDate: '2014-03-04',
        label: 'Harbour Records',
      ),
    ];
  }
}

Online slowDeezer() => SlowDeezer();

GeminiCloud fakeGemini(String key) => FakeGemini();
SnippetSource fakeSnippets() => FakeSnippets();
Online noOnline() => NoOnline();

/// Runs the crew with the fakes. Its own function, so the job's closure
/// holds only what it needs (everything it holds is sent to the isolate).
Future<JobState> runCrew(
  JobsController jobs,
  String db,
  String dir,
  Secrets secrets, {
  Online Function() makeOnline = noOnline,
}) => jobs.start(
  'online',
  cloudCrewJob(
    CrewPlan(dbPath: db, dataDir: dir),
    makeOnline: makeOnline,
    makeSecrets: () => secrets,
    makeGemini: fakeGemini,
    makeSnippets: fakeSnippets,
  ),
);

void main() {
  group('content-hash cache', () {
    test('the audio hash ignores tags', () {
      final audio = Uint8List.fromList(List.generate(400, (i) => i % 251));
      Uint8List withTag(String text) {
        final body = utf8.encode('TIT2${text.padRight(20)}');
        final size = body.length;
        return Uint8List.fromList([
          0x49, 0x44, 0x33, 4, 0, 0, //
          (size >> 21) & 0x7f, (size >> 14) & 0x7f, (size >> 7) & 0x7f,
          size & 0x7f,
          ...body,
          ...audio,
        ]);
      }

      final a = audioSha256Of(withTag('Old title'), 'mp3');
      final b = audioSha256Of(withTag('A much longer new title'), 'mp3');
      expect(a, b);
      expect(a, isNot(audioSha256Of(withTag('x')..[60] ^= 1, 'mp3')));
      expect(audioSha256Of(audio, null), hasLength(64));
    });

    test('scans hash files and hydrate tracks from the cache', () async {
      final music = copyLibrary();
      addTearDown(() => music.parent.deleteSync(recursive: true));
      final cat = Catalogue.open(p.join(music.parent.path, 'c.sqlite3'));
      addTearDown(cat.close);
      expect(
        cat.db.select(
          "SELECT name FROM sqlite_master WHERE name IN ('cloud_analysis_cache','track_embeddings')",
        ),
        hasLength(2),
      );
      cat.db.execute(
        "INSERT INTO library_roots(path, path_key, status, added_at) VALUES (?,?,'online',0)",
        [music.path, music.path.toLowerCase()],
      );
      await runScan(cat);
      final rows = cat.db.select(
        "SELECT id, audio_sha256 FROM tracks WHERE file_name IN "
        "('Sunrise Groove (copy).mp3', 'Lagos Lights - Sunrise Groove.mp3')",
      );
      expect(rows, hasLength(2));
      final sha = rows.first['audio_sha256'] as String;
      expect(rows.last['audio_sha256'], sha, reason: 'same audio, same hash');

      cat.setSetting('cloud_apply_mode', 'fill');
      CloudCache(cat).put(
        sha,
        const CloudAnalysis(
          model: 'gemini-3.8-flash',
          bpm: 121.5,
          camelotKey: '8A',
          energy: 6,
          primaryGenre: 'House',
          subgenre: 'Afro House',
        ),
      );
      // a rescan of unchanged files still hydrates (hash-first, no API call)
      await runScan(cat);
      for (final r in rows) {
        final a = cat.db.select(
          'SELECT method, bpm, energy FROM analysis WHERE track_id=?',
          [r['id']],
        ).first;
        expect(
          (a['method'], a['bpm'], a['energy']),
          ('gemini-3.8-flash', 121.5, 6),
        );
      }
      // Fill empty fields: no genre on the copy, so it is filled at once
      final copy = cat.db
          .select(
            "SELECT id FROM tracks WHERE file_name='Sunrise Groove (copy).mp3'",
          )
          .first['id'];
      expect(
        cat.db.select(
          "SELECT status FROM suggestions WHERE track_id=? AND field='bpm' AND source='Gemini audio'",
          [copy],
        ),
        isNotEmpty,
      );
    });

    test('model JSON is checked before it is trusted', () {
      final a = CloudAnalysis.fromModelJson({
        'bpm': 999,
        'camelot_key': '',
        'musical_key': 'A minor',
        'energy': 14,
        'mood_tags': ['dark', 3],
        'suggested_cues': [
          {'sec': 12.5, 'label': 'Drop'},
          {'sec': -1, 'label': 'bad'},
        ],
      }, 'm');
      expect(a.bpm, isNull);
      expect(a.camelotKey, '8A');
      expect(a.energy, 10);
      expect(a.moodTags, ['dark']);
      expect(a.cues.single.label, 'Drop');
    });
  });

  group('vectors', () {
    test('round trip, cosine, duplicates and crate fit', () {
      final v = normalized([3, 4]);
      expect(decodeVector(encodeVector(v)), v);
      expect(cosine(v, v), closeTo(1, 1e-6));
      final vs = [
        TrackVector(1, 'a', normalized([1, 0, 0])),
        TrackVector(2, 'b', normalized([0.99, 0.05, 0])),
        TrackVector(3, 'c', normalized([0, 1, 0])),
        TrackVector(4, 'd', normalized([0.3, 0.9, 0.3])),
      ];
      final d = findDuplicates(vs);
      expect(d.single.a, 1);
      expect(d.single.b, 2);
      final fit = rankByCentroid(vs, [3], limit: 2);
      expect(fit.first.$1, 4);
    });
  });

  group('AudioSnippetService', () {
    test(
      'cuts 25 s of mono 64k Opus at 0:30 (0:05 for short tracks)',
      () async {
        final tmp = Directory.systemTemp.createTempSync('dja_snip_test');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final input = File(p.join(tmp.path, 'in.mp3'))..writeAsBytesSync([1]);
        final calls = <List<String>>[];
        final svc = AudioSnippetService(
          ffmpegPath: 'ffmpeg',
          temp: tmp,
          run: (exe, args) async {
            calls.add(args);
            File(args[args.indexOf('ogg') + 1]).writeAsBytesSync([79, 103]);
            if (args.contains('mp3')) {
              File(args.last).writeAsBytesSync([73, 68]);
            }
            return ProcessResult(0, 0, '', '');
          },
        );
        final long = await svc.snippet(
          input.path,
          durationMs: 300000,
          mp3: true,
        );
        expect(long.startSec, 30);
        expect(long.opus, [79, 103]);
        expect(long.mp3, [73, 68]);
        final a = calls.first;
        expect(a.sublist(a.indexOf('-ss'), a.indexOf('-ss') + 4), [
          '-ss',
          '30',
          '-t',
          '25',
        ]);
        expect(
          a,
          containsAllInOrder(['-ac', '1', '-c:a', 'libopus', '-b:a', '64k']),
        );
        final short = await svc.snippet(input.path, durationMs: 40000);
        expect(short.startSec, 5);
        expect(short.mp3, isNull);
        // temporary files are deleted at once
        expect(tmp.listSync().whereType<Directory>(), isEmpty);
      },
    );

    test('finds the bundled ffmpeg next to the app', () {
      final tmp = Directory.systemTemp.createTempSync('dja_ff');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final exe = File(
        p.join(
          tmp.path,
          'data',
          'flutter_assets',
          'assets',
          'bin',
          'ffmpeg.exe',
        ),
      )..createSync(recursive: true);
      expect(
        AudioSnippetService.locateFfmpeg(exeDir: tmp.path, env: const {}),
        exe.path,
      );
      expect(
        AudioSnippetService.locateFfmpeg(
          exeDir: p.join(tmp.path, 'nothing'),
          env: const {},
        ),
        isNull,
      );
    });

    test(
      'a real ffmpeg makes Ogg Opus and MP3',
      () async {
        final svc = AudioSnippetService();
        final s = await svc.snippet(
          'test/fixtures/library/Afrobeats/Lagos Lights - Sunrise Groove.mp3',
          durationMs: 2000,
          mp3: true,
        );
        expect(utf8.decode(s.opus.sublist(0, 4)), 'OggS');
        expect(s.mp3, isNotEmpty);
      },
      skip: AudioSnippetService.locateFfmpeg() == null
          ? 'ffmpeg is not installed here'
          : false,
    );
  });

  group('GeminiCloudService', () {
    Map<String, Object?> answer(Object json) => {
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'text': 'thinking...', 'thought': true},
              {'text': jsonEncode(json)},
            ],
          },
          'finishReason': 'STOP',
        },
      ],
    };

    test('audio analysis: the request and the answer', () async {
      late http.Request req;
      final g = GeminiCloudService(
        'AIzaKey',
        client: MockClient((r) async {
          req = r;
          return http.Response(
            jsonEncode(
              answer({
                'bpm': 124,
                'half_or_double_bpm': 62,
                'camelot_key': '5A',
                'musical_key': 'Cm',
                'energy': 8,
                'primary_genre': 'House',
                'subgenre': 'Tech House',
                'mood_tags': ['driving'],
                'intro_end_sec': 30,
                'outro_start_sec': 300,
                'suggested_cues': [
                  {'sec': 64, 'label': 'Drop'},
                ],
              }),
            ),
            200,
          );
        }),
      );
      final a = await g.analyzeAudioSnippet(
        Uint8List.fromList([1, 2, 3]),
        'Track.mp3',
      );
      expect(
        req.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent',
      );
      expect(req.headers['x-goog-api-key'], 'AIzaKey');
      expect(req.url.query, isEmpty, reason: 'the key never goes in the URL');
      final body = jsonDecode(req.body) as Map;
      final parts = body['contents'][0]['parts'] as List;
      expect(parts[0]['inlineData']['mimeType'], 'audio/ogg');
      expect(parts[0]['inlineData']['data'], base64Encode([1, 2, 3]));
      final gc = body['generationConfig'] as Map;
      expect(gc['responseMimeType'], 'application/json');
      expect((gc['responseJsonSchema'] as Map)['required'], contains('bpm'));
      expect(
        (a.bpm, a.camelotKey, a.energy, a.subgenre),
        (124.0, '5A', 8, 'Tech House'),
      );
      expect(a.model, geminiFlashModel);
    });

    test('the Judge maps verdicts back to tracks', () async {
      final g = GeminiCloudService(
        'k',
        client: MockClient(
          (r) async => http.Response(
            jsonEncode(
              answer({
                'verdicts': [
                  {
                    'index': 1,
                    'title': 'Sunrise Groove',
                    'artist': 'Lagos Lights',
                    'version': 'Extended Mix',
                    'album': '',
                    'genre': 'Afro House',
                    'year': 2014,
                    'label': '',
                    'confidence': 88,
                    'evidence': 'Deezer and MusicBrainz agree.',
                  },
                  {'index': 9},
                ],
              }),
            ),
            200,
          ),
        ),
      );
      final v = await g.reconcileMetadataBatch(const [
        TrackReconcileInput(trackId: 10, fileName: 'a.mp3', folder: 'x'),
        TrackReconcileInput(trackId: 11, fileName: 'b.mp3', folder: 'x'),
      ]);
      expect(v.single.trackId, 11);
      expect(v.single.fields['version_label'], 'Extended Mix');
      expect(v.single.fields['year'], '2014');
      expect(v.single.confidence, 88);
    });

    test(
      'embeddings ask gemini-embedding-2 and come back normalised',
      () async {
        late Map body;
        late Uri url;
        final g = GeminiCloudService(
          'k',
          client: MockClient((r) async {
            body = jsonDecode(r.body) as Map;
            url = r.url;
            return http.Response(
              jsonEncode({
                'embedding': {
                  'values': [3, 4],
                },
              }),
              200,
            );
          }),
        );
        final v = await g.generateTrackEmbedding(
          Uint8List.fromList([9]),
          'Artist · Title',
        );
        expect(url.path, endsWith('/models/gemini-embedding-2:embedContent'));
        expect(body['outputDimensionality'], embeddingDimensions);
        final parts = body['content']['parts'] as List;
        expect(parts.first['text'], 'Artist · Title');
        expect(parts.last['inlineData']['mimeType'], 'audio/mpeg');
        expect(v[0], closeTo(0.6, 1e-6));
        expect(v[1], closeTo(0.8, 1e-6));
      },
    );

    test('rate limits are retried; a bad key is explained', () async {
      var n = 0;
      final g = GeminiCloudService(
        'k',
        baseDelay: const Duration(milliseconds: 1),
        client: MockClient((r) async {
          n++;
          if (n < 3) return http.Response('{"error":{"message":"quota"}}', 429);
          return http.Response(jsonEncode(answer({'verdicts': []})), 200);
        }),
      );
      await g.reconcileMetadataBatch(const [
        TrackReconcileInput(trackId: 1, fileName: 'a', folder: 'b'),
      ]);
      expect(n, 3);
      final bad = GeminiCloudService(
        'k',
        client: MockClient(
          (r) async => http.Response(
            '{"error":{"message":"API key not valid. Please pass a valid API key."}}',
            400,
          ),
        ),
      );
      expect(
        () => bad.analyzeAudioSnippet(Uint8List(1), 'x'),
        throwsA(
          isA<GeminiException>().having(
            (e) => e.message,
            'message',
            contains('rejected the API key'),
          ),
        ),
      );
    });

    test('the Assistant only proposes allowed, read-only actions', () async {
      final sent = <Map>[];
      final g = GeminiCloudService(
        'k',
        client: MockClient((r) async {
          sent.add(jsonDecode(r.body) as Map);
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'role': 'model',
                    'parts': [
                      {'text': 'Here you go.'},
                      {
                        'functionCall': {
                          'id': 'c1',
                          'name': 'create_smart_crate',
                          'args': {
                            'name': 'Warm-up',
                            'rules': [
                              {
                                'field': 'bpm',
                                'op': 'between',
                                'value': '118',
                                'value2': '122',
                              },
                            ],
                          },
                        },
                        'thoughtSignature': 'sig',
                      },
                      {
                        'functionCall': {
                          'name': 'delete_files',
                          'args': {'all': true},
                        },
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        }),
      );
      final r = await g.assistantChatAndActions(const [], 'warm-up crate');
      expect(r.text, 'Here you go.');
      expect([for (final a in r.actions) a.name], ['create_smart_crate']);
      final decl = [
        for (final f
            in (sent.first['tools'][0]['functionDeclarations'] as List))
          f['name'],
      ];
      expect(decl.toSet(), assistantActions);
      // the next message answers the tool call and keeps its signature
      await g.assistantChatAndActions(r.history, 'thanks');
      final contents = sent.last['contents'] as List;
      expect(jsonEncode(contents[1]), contains('"thoughtSignature":"sig"'));
      final last = contents.last['parts'] as List;
      expect(last.first['functionResponse']['id'], 'c1');
      // and the card becomes a valid smart-crate rule set
      final rules = rulesFromAction(r.actions.single.args);
      expect(() => compileRules(rules, 192), returnsNormally);
      expect((rules['rules'] as List).single['value'], [118, 122]);
    });

    test('trimmed history never starts with a tool answer', () {
      final h = trimHistory([
        {'role': 'model', 'parts': []},
        {
          'role': 'user',
          'parts': [
            {'functionResponse': {}},
          ],
        },
        {
          'role': 'user',
          'parts': [
            {'text': 'hi'},
          ],
        },
      ]);
      expect(h.single['parts'], [
        {'text': 'hi'},
      ]);
    });
  });

  group('Discovery', () {
    test('reads Spotify CSVs and YouTube titles', () {
      final csv = parseTracklist(
        'Track URI,Track Name,Artist Name(s),Album Name\n'
        'spotify:x,"Harder, Better",Daft Punk,Discovery\n',
      );
      expect(
        (csv.single.artist, csv.single.title),
        ('Daft Punk', 'Harder, Better'),
      );
      final yt = parseTracklist(
        '1. Black Coffee - Drive (Official Video)\nnot a track\n',
      );
      expect((yt.single.artist, yt.single.title), ('Black Coffee', 'Drive'));
    });
  });

  test('the crew: Scout, Librarian, Gemini Brain and Clerk', () async {
    final music = copyLibrary();
    final app = AppSession(
      dbPath: p.join(music.parent.path, 'catalogue.sqlite3'),
      online: NoOnline(),
      secrets: MemorySecrets(),
      onlineFactory: noOnline,
      geminiFactory: fakeGemini,
      snippetFactory: fakeSnippets,
    );
    addTearDown(() async {
      await app.close();
      music.parent.deleteSync(recursive: true);
    });
    app.roots.add(music.path);
    await runScan(app.cat);
    app.settings
      ..setSecret('gemini', 'AIzaTest')
      ..setService('gemini', true)
      ..set('cloud_apply_mode', 'review');
    final st = await runCrew(app.jobs, app.dbPath, app.dataDir, app.secrets);
    expect(st.state, 'completed', reason: '${st.message}');
    final report = lastAnalyseReport(app.cat)!;
    final tracks = report['tracks'] as int;
    expect(tracks, greaterThan(3));
    // copies share one request
    expect(report['analysed'] as int, lessThan(tracks));
    expect(app.cloudCache.size, report['analysed']);
    expect(app.embeddings.count, greaterThan(0));
    // Review first: findings wait under Changes, nothing applied
    expect(report['applied'], 0);
    final id =
        app.cat.db
                .select(
                  "SELECT id FROM tracks WHERE file_name='Lagos Lights - Sunrise Groove.mp3'",
                )
                .first['id']
            as int;
    final pending = app.suggestions
        .list(status: 'pending', trackId: id)
        .map((s) => (s.field, s.source))
        .toSet();
    expect(pending, contains(('record_label', 'Gemini Judge')));
    expect(app.analysis.get(id)!['energy'], 7);
    // a second run finds everything cached and checked
    final again = await runCrew(app.jobs, app.dbPath, app.dataDir, app.secrets);
    expect(again.state, 'completed');
    expect(lastAnalyseReport(app.cat)!['analysed'] ?? 0, 0);
    // Discovery: an exact local match needs no Gemini
    final m = await matchTracklist(app.cat, const [
      TracklistLine('Lagos Lights', 'Sunrise Groove'),
    ]);
    expect(m.single.trackId, isNotNull);
    expect(
      OnlineMetadataService.forCatalogue(
        app.cat,
        NoOnline(),
        app.secrets,
      ).isEmpty,
      isTrue,
    );
  });

  test('the crew pipeline: Librarian, Gemini and the Judge together', () async {
    final music = copyLibrary();
    final app = AppSession(
      dbPath: p.join(music.parent.path, 'catalogue.sqlite3'),
      online: NoOnline(),
      secrets: MemorySecrets(),
      onlineFactory: slowDeezer,
      geminiFactory: fakeGemini,
      snippetFactory: fakeSnippets,
    );
    addTearDown(() async {
      await app.close();
      music.parent.deleteSync(recursive: true);
    });
    app.roots.add(music.path);
    await runScan(app.cat);
    app.settings
      ..setSecret('gemini', 'AIzaTest')
      ..setService('gemini', true)
      ..setService('deezer', true)
      ..set('cloud_apply_mode', 'review');
    final st = await runCrew(
      app.jobs,
      app.dbPath,
      app.dataDir,
      app.secrets,
      makeOnline: slowDeezer,
    );
    expect(st.state, 'completed', reason: '${st.message}');
    final report = lastAnalyseReport(app.cat)!;
    expect(report['judged'] as int, greaterThan(0));
    expect('${report['summary']}', contains('service(s) found candidates'));
    // the Librarian's answers are kept for the next run
    final kept =
        app.cat.db
                .select('SELECT COUNT(*) AS n FROM metadata_lookup_cache')
                .first['n']
            as int;
    expect(kept, greaterThan(0));
    final again = await runCrew(
      app.jobs,
      app.dbPath,
      app.dataDir,
      app.secrets,
      makeOnline: slowDeezer,
    );
    expect(again.state, 'completed');
    expect(lastAnalyseReport(app.cat)!['analysed'] ?? 0, 0);
  });
}
