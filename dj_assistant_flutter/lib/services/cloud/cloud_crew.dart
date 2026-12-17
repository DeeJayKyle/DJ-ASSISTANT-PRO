import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../../core/analysis_store.dart';
import '../../core/autopilot.dart';
import '../../core/audio_sha.dart';
import '../../core/catalogue.dart';
import '../../core/cloud_cache.dart';
import '../../core/embeddings.dart';
import '../../core/file_sync.dart';
import '../../core/jobs.dart';
import '../../core/safe_write.dart';
import '../../core/serato_library.dart';
import '../../core/serato_sync.dart';
import '../../core/settings.dart';
import '../../core/suggestions.dart';
import '../../online/online.dart';
import 'audio_snippet_service.dart';
import 'cover_art.dart';
import 'gemini_cloud_service.dart';
import 'online_metadata_service.dart';
import 'throughput.dart';
import 'transcode_check.dart';

/// The four stages of the Cloud Analysis crew, in order.
const crewStages = [
  (
    'Scout',
    'Finds tracks whose audio is not in the cache or whose tags are incomplete.',
  ),
  (
    'Librarian',
    'Asks MusicBrainz, Deezer, GetSongBPM and Last.fm (the ones you switched on).',
  ),
  (
    'Gemini Brain',
    'Hears a 25-second snippet, judges the metadata and makes sound-alike vectors.',
  ),
  (
    'Clerk',
    'Caches the analysis and writes the findings into Changes (Suggestions).',
  ),
];

/// The stage (1–4) a crew progress message is about, or null.
int? crewStageOf(String? message) {
  final m = RegExp(r'^\[(\d)/4\]').firstMatch(message ?? '');
  return m == null ? null : int.parse(m.group(1)!);
}

/// What the crew can work on.
const analyseScopes = {
  'new': 'New and incomplete tracks',
  'all': 'Every track (check all again)',
  'ids': 'The tracks you chose',
};

/// Gemini requests at once when a run starts. The crew then widens this by
/// itself until the key's quota answers "busy" (HTTP 429), and narrows it
/// again; see [AdaptiveLimiter].
const geminiStartWidth = 6;

/// The most Gemini requests at once (Settings can lower it with
/// `gemini_max_parallel`).
const geminiMaxWidth = 24;

/// Judge batches at once.
const judgeConcurrency = 3;

/// How many tracks the Librarian looks up at once (each provider still
/// keeps its own speed limit, so this only keeps every provider busy).
const librarianConcurrency = 16;

/// ffmpeg processes (and file hashes) at once: the computer's cores, 2–8.
int get snippetWorkers => Platform.numberOfProcessors.clamp(2, 8);

class CrewPlan {
  const CrewPlan({
    required this.dbPath,
    required this.dataDir,
    this.scope = 'new',
    this.ids,
    this.seratoDirs = const [],
  });
  final String dbPath, dataDir, scope;
  final List<int>? ids;
  final List<String> seratoDirs;
}

const _present =
    "t.presence='present' AND t.read_status='ok' AND t.media_kind IS NOT 'video'";

List<int> _ids(Catalogue cat, String where, [List<Object?> args = const []]) =>
    [
      for (final r in cat.db.select(
        'SELECT t.id FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
        'WHERE $_present AND ($where) ORDER BY t.id',
        args,
      ))
        r['id'] as int,
    ];

/// The tracks a run covers.
List<int> analyseScope(
  Catalogue cat,
  String scope,
  List<int>? chosen,
) => switch (scope) {
  'ids' => [
    for (final i in _ids(cat, '1'))
      if (chosen?.contains(i) ?? false) i,
  ],
  'all' => _ids(cat, '1'),
  _ => _ids(
    cat,
    't.id NOT IN (SELECT track_id FROM catalog_checked) OR '
    "t.id NOT IN (SELECT track_id FROM analysis WHERE status='ok') OR "
    't.audio_sha256 IS NULL OR '
    't.audio_sha256 NOT IN (SELECT audio_sha256 FROM cloud_analysis_cache) OR '
    'COALESCE(u.title, t.title) IS NULL OR COALESCE(u.artist, t.artist) IS NULL OR '
    'COALESCE(u.genre, t.genre) IS NULL OR COALESCE(u.year, t.year) IS NULL OR '
    'COALESCE(u.bpm, t.bpm_tag) IS NULL OR COALESCE(u.musical_key, t.key_tag) IS NULL',
  ),
};

/// Fills empty artist and title fields from file names. Returns how many.
int fillFromNames(Catalogue cat, List<int> ids) {
  final svc = SuggestionsService(cat)..generateLocal();
  if (ids.isEmpty) return 0;
  final inScope = ids.toSet();
  var n = 0;
  for (final r in cat.db.select(
    "SELECT id, track_id FROM suggestions WHERE status='pending' "
    "AND field IN ('artist','title') AND current_value IS NULL "
    "AND source IN ('File name','Folder name') ORDER BY confidence DESC",
  )) {
    if (!inScope.contains(r['track_id'])) continue;
    final still = cat.db.select(
      "SELECT 1 FROM suggestions WHERE id=? AND status='pending'",
      [r['id']],
    );
    if (still.isEmpty) continue;
    try {
      svc.accept(r['id'] as int, by: 'auto');
      n++;
    } on Object {
      // left for the DJ
    }
  }
  return n;
}

/// Tracks whose metadata the Librarian and the Judge still need to see.
/// "New" runs skip tracks with genre, year, album and label all filled and
/// tracks checked in the last 90 days; "every track" and chosen tracks are
/// always asked.
List<int> metadataScope(Catalogue cat, String scope, List<int> ids) {
  if (scope != 'new' || ids.isEmpty) return ids;
  final since = nowMs() - 90 * 24 * 3600 * 1000;
  final want = ids.toSet();
  return [
    for (final r in cat.db.select(
      'SELECT t.id FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
      'WHERE t.id NOT IN (SELECT track_id FROM catalog_checked WHERE checked_at>?) '
      "AND (NULLIF(TRIM(COALESCE(u.genre, t.genre)), '') IS NULL "
      'OR COALESCE(u.year, t.year) IS NULL '
      "OR NULLIF(TRIM(COALESCE(u.album, t.album)), '') IS NULL "
      "OR NULLIF(TRIM(COALESCE(u.record_label, t.label)), '') IS NULL) "
      'ORDER BY t.id',
      [since],
    ))
      if (want.contains(r['id'])) r['id'] as int,
  ];
}

/// One track's facts the stages pass along.
class _Track {
  _Track(Map<String, Object?> r)
    : id = r['id'] as int,
      path = r['path'] as String,
      fileName = r['file_name'] as String,
      folder = p.basename(p.dirname(r['path'] as String)),
      durationMs = r['duration_ms'] as int?,
      sha = r['audio_sha256'] as String?,
      tags = {
        'title': r['title'],
        'artist': r['artist'],
        'album': r['album'],
        'genre': r['genre'],
        'year': r['year'],
        'label': r['label'],
        'bpm': r['bpm'],
        'key': r['k'],
        'comment': r['comment'],
      };
  final int id;
  final String path, fileName, folder;
  final int? durationMs;
  String? sha;
  final Map<String, Object?> tags;
  CloudAnalysis? audio;
  List<MetadataCandidate> candidates = const [];

  String get artist => '${tags['artist'] ?? ''}'.trim();
  String get title => '${tags['title'] ?? ''}'.trim();

  String get metadataText => [
    if (artist.isNotEmpty) artist,
    if (title.isNotEmpty) title,
    if (tags['genre'] != null) '${tags['genre']}',
    fileName,
  ].join(' · ');
}

List<_Track> _load(Catalogue cat, List<int> ids) {
  final out = <_Track>[];
  for (var i = 0; i < ids.length; i += 500) {
    final chunk = ids.sublist(i, (i + 500).clamp(0, ids.length));
    out.addAll([
      for (final r in cat.db.select(
        'SELECT t.id, t.path, t.file_name, t.duration_ms, t.audio_sha256, '
        'COALESCE(u.title, t.title) AS title, COALESCE(u.artist, t.artist) AS artist, '
        'COALESCE(u.album, t.album) AS album, COALESCE(u.genre, t.genre) AS genre, '
        'COALESCE(u.year, t.year) AS year, COALESCE(u.record_label, t.label) AS label, '
        'COALESCE(u.bpm, t.bpm_tag) AS bpm, COALESCE(u.musical_key, t.key_tag) AS k, '
        't.comment FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
        'WHERE t.id IN (${chunk.join(',')}) ORDER BY t.id',
      ))
        _Track(r),
    ]);
  }
  return out;
}

/// The Cloud Analysis crew as one pausable, cancellable background job.
/// The factories build the online side inside the job's isolate.
///
/// 1. **Scout**: names from file names, Serato's own BPM/key, the audio
///    SHA-256 of tracks scanned before 3.0, and every cache hit applied at
///    once with no API call.
/// 2. **Librarian**: the opt-in metadata services, concurrently.
/// 3. **Gemini Brain**: snippet → gemini-3.8-flash analysis, the Judge in
///    batches of [reconcileBatchSize], and gemini-embedding-2 vectors.
/// 4. **Clerk**: the cache, Suggestions (honouring the apply mode), then
///    applied changes into the files and Serato.
JobBody cloudCrewJob(
  CrewPlan plan, {
  required Online Function() makeOnline,
  required Secrets Function() makeSecrets,
  GeminiCloud Function(String apiKey)? makeGemini,
  SnippetSource Function()? makeSnippets,
  PcmDecoder Function()? makeDecoder,
}) => (ctx) async {
  final cat = Catalogue.open(plan.dbPath);
  final steps = <String>[];
  final errors = <String>{};
  final started = DateTime.now();
  void note(Object e) {
    if (errors.length < 50) errors.add('$e'.split('\n').first);
  }

  try {
    final ids = analyseScope(cat, plan.scope, plan.ids);
    if (ids.isEmpty) {
      const m = 'Nothing to do: every track is analysed and checked.';
      ctx
        ..message = m
        ..result = {'summary': m};
      return;
    }
    final secrets = makeSecrets();
    final geminiKey = serviceEnabled(cat, 'gemini')
        ? secrets.get('gemini')
        : null;
    final gemini = geminiKey == null
        ? null
        : (makeGemini ?? (k) => GeminiCloudService(k))(geminiKey);
    final wantVectors = (cat.getSetting('cloud_embeddings') ?? '1') == '1';
    final mode = ApplyMode.of(cat);
    final cache = CloudCache(cat);
    final vectors = EmbeddingStore(cat);

    // ---------------------------------------------------------------- Scout
    ctx.message = '[1/4] Scout: reading names and Serato\'s analysis…';
    final named = fillFromNames(cat, ids);
    if (named > 0) steps.add('$named field(s) filled from file names');
    final fixed = autopilotLocalFixes(cat);
    if (fixed > 0) steps.add('Autopilot fixed $fixed empty field(s) offline');
    if (await ctx.checkpoint()) return;
    final (fromSerato, _) = syncSeratoAnalysis(cat, plan.seratoDirs, ids: ids);
    if (fromSerato > 0) steps.add('Serato BPM/key for $fromSerato track(s)');

    final tracks = _load(cat, ids);
    final unhashed = tracks.where((t) => t.sha == null).toList();
    ctx
      ..total = unhashed.length
      ..progressTo(0);
    // read and hash several files at once, each in its own isolate
    await runPool(unhashed, () => snippetWorkers, ctx.checkpoint, (t) async {
      ctx.message = '[1/4] Scout: fingerprinting ${t.fileName}';
      t.sha = await _hashInIsolate(t.path);
      if (t.sha != null) {
        cat.db.execute('UPDATE tracks SET audio_sha256=? WHERE id=?', [
          t.sha,
          t.id,
        ]);
      }
      ctx.tick(ok: t.sha != null);
    });
    if (await ctx.checkpoint()) return;
    final hydrated = cache.hydrateAll();
    if (hydrated > 0) {
      steps.add('$hydrated track(s) from the analysis cache (no API call)');
    }
    final needAudio = [
      for (final t in tracks)
        if (t.sha != null && cache.get(t.sha!) == null) t,
    ];
    for (final t in tracks) {
      if (t.sha != null) t.audio = cache.get(t.sha!);
    }
    final metaIds = metadataScope(cat, plan.scope, ids).toSet();
    final needMeta = [
      for (final t in tracks)
        if (metaIds.contains(t.id)) t,
    ];
    final needVector = !wantVectors
        ? const <_Track>[]
        : [
            for (final t in tracks)
              if (t.sha != null && !vectors.has(t.id)) t,
          ];

    if (gemini == null) {
      steps.add(
        'Gemini is off, so ${needAudio.length} track(s) wait for analysis '
        '(turn it on and add your key on the Analyse page)',
      );
    }

    // -------------------------------- Librarian, Gemini Brain and the Judge
    // They run together as a pipeline: Gemini listens while the Librarian
    // asks the metadata services, and each Judge batch starts as soon as
    // its tracks have both answers, so the run takes about as long as its
    // slowest part instead of the sum of all three.
    final lib = OnlineMetadataService.forCatalogue(cat, makeOnline(), secrets)
      ..whenNeeded = (cat.getSetting('librarian_when_needed') ?? '1') == '1'
      ..cache = LookupCache(cat);
    final verdicts = <ReconcileVerdict>[];
    final heardShas = <String>{};
    var analysed = 0, embedded = 0, found = 0, fromLookupCache = 0;
    var libDone = 0, listened = 0, judged = 0;
    if (gemini != null) {
      final maxWidth =
          int.tryParse(cat.getSetting('gemini_max_parallel') ?? '') ??
          geminiMaxWidth;
      final listenLimit = AdaptiveLimiter(
        start: geminiStartWidth,
        max: maxWidth.clamp(1, 64),
      );
      final embedLimit = AdaptiveLimiter(
        start: geminiStartWidth,
        max: maxWidth.clamp(1, 64),
      );
      if (gemini is GeminiCloudService) {
        gemini.onThrottle = () {
          listenLimit.backOff();
          embedLimit.backOff();
        };
      }
      final snippets = (makeSnippets ?? AudioSnippetService.new)();
      final ffmpeg = Gate(snippetWorkers);
      final judgeGate = Gate(judgeConcurrency);

      // one request per distinct audio: copies of a file share the answer
      final bySha = <String, List<_Track>>{};
      for (final t in tracks) {
        if (t.sha != null) (bySha[t.sha!] ??= []).add(t);
      }
      final audioShas = {for (final t in needAudio) t.sha!};
      final vectorIds = {for (final t in needVector) t.id};
      final vectorShas = {for (final t in needVector) t.sha!};
      final work = [
        for (final MapEntry(key: sha, value: group) in bySha.entries)
          if (audioShas.contains(sha) || vectorShas.contains(sha)) group.first,
      ];
      final useLibrarian = !lib.isEmpty && needMeta.isNotEmpty;
      if (lib.isEmpty && needMeta.isNotEmpty) {
        steps.add(
          'no metadata services are on; the Judge used tags and audio only',
        );
      }

      // what each Judge input waits for
      final heard = {for (final sha in audioShas) sha: Completer<void>()};
      final looked = {for (final t in needMeta) t.id: Completer<void>()};
      ctx
        ..total =
            work.length + (useLibrarian ? needMeta.length : 0) + needMeta.length
        ..progressTo(0);
      void show() {
        final parts = [
          if (work.isNotEmpty)
            'heard $listened of ${work.length} '
                '(${listenLimit.width} at once)',
          if (useLibrarian) 'Librarian $libDone of ${needMeta.length}',
          if (needMeta.isNotEmpty) 'Judge $judged of ${needMeta.length}',
        ];
        final stage = listened < work.length || needMeta.isNotEmpty ? 3 : 2;
        ctx.message =
            '[$stage/4] ${stage == 3 ? 'Gemini Brain' : 'Librarian'}: '
            '${parts.join(' · ')}';
      }

      // the Judge: batches fill as tracks become ready
      final ready = <_Track>[];
      final judging = <Future<void>>[];
      void judge(List<_Track> batch) {
        judging.add(
          judgeGate.run(() async {
            if (await ctx.checkpoint()) return;
            try {
              final v = await gemini.reconcileMetadataBatch([
                for (final t in batch)
                  TrackReconcileInput(
                    trackId: t.id,
                    fileName: t.fileName,
                    folder: t.folder,
                    tags: t.tags,
                    audio: t.audio,
                    candidates: t.candidates,
                  ),
              ]);
              verdicts.addAll(v);
              for (final _ in batch) {
                ctx.tick();
              }
            } on Object catch (e) {
              note(e);
              for (final _ in batch) {
                ctx.tick(ok: false);
              }
            }
            judged += batch.length;
            show();
          }),
        );
      }

      void readyForJudge(_Track t) {
        ready.add(t);
        if (ready.length >= reconcileBatchSize) {
          judge(List.of(ready));
          ready.clear();
        }
      }

      final waits = [
        for (final t in needMeta)
          Future.wait([
            looked[t.id]!.future,
            if (heard[t.sha] case final h?) h.future,
          ]).then((_) => readyForJudge(t)),
      ];

      // the Librarian
      final Future<void> librarian = useLibrarian
          ? runPool(needMeta, () => librarianConcurrency, ctx.checkpoint, (
              t,
            ) async {
              try {
                final res = await lib.lookup(
                  t.artist,
                  t.title,
                  needBpmKey: t.tags['bpm'] == null || t.tags['key'] == null,
                );
                t.candidates = res.candidates;
                if (res.candidates.isNotEmpty) found++;
                if (res.cached) fromLookupCache++;
                res.errors.forEach((k, v) => note('$k: $v'));
              } on Object catch (e) {
                note(e);
              }
              libDone++;
              ctx.tick();
              show();
              looked[t.id]!.complete();
            })
          : Future<void>.sync(() {
              for (final c in looked.values) {
                c.complete();
              }
            });

      // Gemini listening: snippets made ahead on every core, requests as
      // wide as the key allows
      Future<void> listenTo(_Track t, AudioSnippet? snip, Object? err) async {
        final sha = t.sha!;
        final group = bySha[sha]!;
        final wantAudio = audioShas.contains(sha);
        final wantVec = vectorShas.contains(sha);
        try {
          if (snip == null) throw err ?? StateError('no snippet');
          // a copy of the same audio elsewhere already has a vector
          final reuse = wantVec
              ? vectors.bySha(sha, geminiEmbeddingModel)
              : null;
          bool busy(Object e) => e is GeminiException && e.status == 429;
          await Future.wait([
            if (wantAudio)
              listenLimit
                  .run(
                    () => gemini.analyzeAudioSnippet(
                      snip.opus,
                      t.fileName,
                      startSec: snip.startSec,
                    ),
                    isThrottle: busy,
                  )
                  .then((a) {
                    cache.put(sha, a);
                    for (final g in group) {
                      g.audio = a;
                    }
                    heardShas.add(sha);
                    analysed++;
                  }),
            if (wantVec)
              (reuse != null
                      ? Future.value(reuse)
                      : embedLimit.run(
                          () => gemini.generateTrackEmbedding(
                            snip.mp3 ?? snip.opus,
                            t.metadataText,
                            mimeType: snip.mp3 != null
                                ? 'audio/mpeg'
                                : 'audio/ogg',
                          ),
                          isThrottle: busy,
                        ))
                  .then((v) {
                    for (final g in group) {
                      if (vectorIds.contains(g.id)) {
                        vectors.put(g.id, sha, geminiEmbeddingModel, v);
                      }
                    }
                    embedded++;
                  }),
          ]);
          ctx.tick();
        } on Object catch (e) {
          note(e);
          for (final g in wantAudio ? group : const <_Track>[]) {
            final hasOk = cat.db.select(
              "SELECT 1 FROM analysis WHERE track_id=? AND status='ok'",
              [g.id],
            ).isNotEmpty;
            if (!hasOk) {
              AnalysisStore(cat).storeError(g.id, geminiFlashModel, '$e');
            }
          }
          ctx.tick(ok: false);
        } finally {
          listened++;
          show();
          if (!(heard[sha]?.isCompleted ?? true)) heard[sha]!.complete();
        }
      }

      Future<void> listening() async {
        final inFlight = <Future<void>>{};
        await for (final (t, snip, err) in prefetch<_Track, AudioSnippet>(
          work,
          (t) => ffmpeg.run(
            () => snippets.snippet(
              t.path,
              durationMs: t.durationMs,
              mp3:
                  vectorShas.contains(t.sha) &&
                  vectors.bySha(t.sha!, geminiEmbeddingModel) == null,
            ),
          ),
          ahead: snippetWorkers * 6,
        )) {
          // keep only a few snippets waiting, so memory stays small
          while (inFlight.length >= listenLimit.width * 2) {
            await Future.any(inFlight);
          }
          if (await ctx.checkpoint()) break;
          late final Future<void> f;
          f = listenTo(t, snip, err).whenComplete(() => inFlight.remove(f));
          inFlight.add(f);
        }
        await Future.wait(inFlight);
      }

      show();
      await Future.wait([librarian, listening()]);
      if (await ctx.checkpoint()) return;
      // a cancelled or failed listen still frees its tracks for the Judge
      for (final c in [...heard.values, ...looked.values]) {
        if (!c.isCompleted) c.complete();
      }
      await Future.wait(waits);
      if (ready.isNotEmpty) judge(List.of(ready));
      await Future.wait(judging);
      if (await ctx.checkpoint()) return;

      if (useLibrarian) {
        steps.add(
          '${lib.enabled.length} service(s) found candidates for '
          '$found of ${needMeta.length} track(s)'
          '${fromLookupCache > 0 ? ' ($fromLookupCache remembered from earlier runs)' : ''}',
        );
      }
      if (work.isNotEmpty) {
        steps.add(
          'Gemini heard $analysed track(s)'
          '${embedded > 0 ? ' and made $embedded sound-alike vector(s)' : ''}'
          ', up to ${listenLimit.width} at once'
          '${listenLimit.throttled > 0 ? ' (slowed down ${listenLimit.throttled}× for the key\'s quota)' : ''}',
        );
      }
    }

    // ---------------------------------------------------------------- Clerk
    ctx.message = '[4/4] Clerk: writing findings into Changes…';
    var fromAudio = 0;
    for (final t in tracks) {
      if (t.audio != null && heardShas.contains(t.sha)) {
        cache.applyTo(t.id, t.audio!);
        fromAudio++;
      }
    }
    var suggested = 0, applied = 0;
    final checkedAt = nowMs();
    for (final v in verdicts) {
      final before = _pending(cat, v.trackId);
      applied += suggestAndApply(
        cat,
        v.trackId,
        v.fields,
        source: 'Gemini Judge',
        evidence: v.evidence.isEmpty
            ? 'Reconciled by $geminiFlashModel.'
            : v.evidence,
        confidence: v.confidence / 100,
        mode: mode,
      );
      suggested += _pending(cat, v.trackId) - before;
      cat.db.execute(
        'INSERT OR REPLACE INTO catalog_checked (track_id, checked_at) VALUES (?,?)',
        [v.trackId, checkedAt],
      );
    }
    if (fromAudio > 0 || verdicts.isNotEmpty) {
      steps.add(
        '${mode.label}: $applied change(s) applied'
        '${suggested > 0 ? ', $suggested waiting for review under Changes' : ''}',
      );
    }

    // applied changes into the files, then Serato
    var written = 0, failed = 0;
    if (fileSyncOn(cat) && fileSyncQueued(cat) > 0) {
      ctx.message = '[4/4] Clerk: writing the changes into your music files…';
      final (w, _, f) = await flushFileSync(cat, dataDir: plan.dataDir);
      written += w;
      failed += f;
    }
    if (written > 0 || failed > 0) {
      steps.add(
        'wrote $written file(s)${failed > 0 ? ' ($failed could not be written)' : ''}',
      );
    }
    // cover art for files with none, from the covers the Librarian found
    if (autoCoverArtOn(cat) && !ctx.cancelled) {
      final writer = SafeWriteService(cat, plan.dataDir);
      final due = writer.enabled ? coverArtDue(cat, ids) : const <int>[];
      if (due.isNotEmpty) {
        ctx.message = '[4/4] Clerk: adding cover art…';
        final art = await addMissingCovers(cat, lib.online, writer, due);
        if (art.summary.isNotEmpty) steps.add(art.summary);
      }
    }
    // fake-bitrate check of the new songs (reads only)
    // (skipped quietly without ffmpeg; the button says why)
    if (autoTranscodeCheckOn(cat) &&
        !ctx.cancelled &&
        (makeDecoder != null || AudioSnippetService.locateFfmpeg() != null)) {
      final due = transcodeDue(cat, ids);
      if (due.isNotEmpty) {
        ctx.message =
            '[4/4] Clerk: checking ${due.length} file(s) for fake bitrates…';
        try {
          final t = await runTranscodeCheck(
            cat,
            due,
            decode: makeDecoder?.call(),
          );
          if (t.summary.isNotEmpty) steps.add(t.summary);
        } on SnippetException catch (e) {
          note(e);
        }
      }
    }
    if (seratoSyncQueued(cat) > 0) {
      ctx.message = "[4/4] Clerk: updating Serato's library…";
      final (st, sf, n) = flushSeratoSync(
        cat,
        plan.seratoDirs,
        backupsDir: p.join(plan.dataDir, 'serato_backups'),
      );
      if (n != null) {
        steps.add("Serato's library waits until Serato DJ is closed ($n)");
      } else if (st > 0) {
        steps.add('updated $sf field(s) of $st track(s) in Serato');
      }
    }
    if (errors.isNotEmpty) {
      steps.add('problems: ${errors.take(3).join('; ')}');
    }

    final secs = DateTime.now().difference(started).inSeconds;
    final took = secs < 90 ? '$secs s' : '${(secs / 60).round()} min';
    final summary =
        'Checked ${ids.length} track(s) in $took: ${steps.isEmpty ? 'nothing needed doing' : steps.join('; ')}.';
    final report = {
      'finished_at': nowMs(),
      'tracks': ids.length,
      'analysed': analysed,
      'embedded': embedded,
      'judged': verdicts.length,
      'applied': applied,
      'suggested': suggested,
      'seconds': secs,
      'summary': summary,
      'files_written': written,
      'files_failed': failed,
      'errors': errors.take(10).toList(),
    };
    cat.setSetting('analyse_report', jsonEncode(report));
    ctx
      ..message = summary
      ..result = report;
  } finally {
    cat.close();
  }
};

/// [audioSha256] in a fresh isolate: only the path crosses over.
Future<String?> _hashInIsolate(String path) =>
    Isolate.run(() => audioSha256(path));

int _pending(Catalogue cat, int trackId) =>
    cat.db.select(
          "SELECT COUNT(*) AS n FROM suggestions WHERE track_id=? AND status='pending'",
          [trackId],
        ).first['n']
        as int;

/// The last run's report, if any.
Map<String, Object?>? lastAnalyseReport(Catalogue cat) {
  final raw = cat.getSetting('analyse_report');
  if (raw == null) return null;
  try {
    return Map<String, Object?>.from(jsonDecode(raw) as Map);
  } on Object {
    return null;
  }
}
