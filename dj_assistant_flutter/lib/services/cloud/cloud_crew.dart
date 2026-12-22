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
import 'tag_race.dart';
import 'throughput.dart';
import 'transcode_check.dart';

/// The four stages of the Cloud Analysis crew, in order.
const crewStages = [
  (
    'Scout',
    'Reads file names and finds tracks that still need tags or listening.',
  ),
  (
    'Tag race',
    'Asks Google Search, YouTube Music and YouTube at once; the first with '
        'genre and year wins. Google searches again, harder, for whatever '
        'is still missing.',
  ),
  (
    'Gemini Brain',
    'Hears a 25-second snippet for energy, mood and cues, and makes '
        'sound-alike vectors.',
  ),
  (
    'Clerk',
    'Writes the changes into your files and Serato, and adds cover art.',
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

/// The tracks a run covers. "New" means: never looked up by the tag sources
/// ([metadataScope], when any is on), not heard by Gemini ([listen]), or
/// without an artist, title or audio fingerprint.
List<int> analyseScope(
  Catalogue cat,
  String scope,
  List<int>? chosen, {
  bool listen = true,
  bool race = true,
}) {
  final all = _ids(cat, '1');
  if (scope == 'all') return all;
  if (scope == 'ids') {
    final want = {...?chosen};
    return [
      for (final i in all)
        if (want.contains(i)) i,
    ];
  }
  final due = {
    if (race) ...metadataScope(cat, scope, all),
    ..._ids(
      cat,
      't.audio_sha256 IS NULL OR '
      '${listen ? 't.audio_sha256 NOT IN (SELECT audio_sha256 FROM cloud_analysis_cache) OR ' : ''}'
      'COALESCE(u.title, t.title) IS NULL OR COALESCE(u.artist, t.artist) IS NULL',
    ),
  };
  return [
    for (final i in all)
      if (due.contains(i)) i,
  ];
}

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

/// The setting that says the DJ has agreed to look up the whole library (the
/// Analyse page asks first, showing how many searches it takes).
const wholeLibraryOk = 'tag_race_library_ok';

/// Tracks the tag sources still need to see. "New" runs take tracks never
/// looked up, and those without a genre or year again after 90 days. Until
/// the DJ has agreed to a whole-library run ([wholeLibraryOk]) only songs
/// added since the sources were switched on count as new. "Every track" and
/// chosen tracks are always looked up.
List<int> metadataScope(Catalogue cat, String scope, List<int> ids) {
  if (scope != 'new' || ids.isEmpty) return ids;
  final want = ids.toSet();
  final since = cat.getSetting(wholeLibraryOk) == '1'
      ? 0
      : int.tryParse(cat.getSetting('tag_race_since') ?? '') ?? nowMs();
  return [
    for (final r in cat.db.select(
      'SELECT t.id FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
      'LEFT JOIN catalog_checked c ON c.track_id=t.id '
      'WHERE (c.track_id IS NULL AND t.first_seen_at>=?) OR (c.checked_at<? '
      "AND (NULLIF(TRIM(COALESCE(u.genre, t.genre)), '') IS NULL "
      'OR COALESCE(u.year, t.year) IS NULL)) ORDER BY t.id',
      [since, nowMs() - 90 * 24 * 3600 * 1000],
    ))
      if (want.contains(r['id'])) r['id'] as int,
  ];
}

/// What a run would ask of the tag sources: tracks, and Google searches
/// (one per song not already answered).
class RaceEstimate {
  const RaceEstimate(this.tracks, this.googleSearches);
  final int tracks, googleSearches;
}

/// [RaceEstimate] for [scope], as if the DJ had agreed to the whole library.
RaceEstimate estimateRace(
  Catalogue cat,
  Secrets secrets,
  String scope,
  List<int>? chosen,
) {
  final sources = TagRace.activeSources(cat, secrets);
  if (sources.isEmpty) return const RaceEstimate(0, 0);
  final ids = analyseScope(cat, scope == 'new' ? 'all' : scope, chosen).toSet();
  final cache = SourceCache(cat);
  final songs = <String>{};
  var tracks = 0;
  for (final r in cat.db.select(
    'SELECT t.id, COALESCE(u.artist, t.artist, \'\') AS a, '
    'COALESCE(u.title, t.title, t.file_name) AS ti, c.checked_at '
    'FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
    'LEFT JOIN catalog_checked c ON c.track_id=t.id',
  )) {
    if (!ids.contains(r['id'])) continue;
    if (scope == 'new' && r['checked_at'] != null) continue;
    tracks++;
    final a = r['a'] as String, t = r['ti'] as String;
    if (sources.contains(googleSource) &&
        !songs.contains(SourceCache.songKey(a, t)) &&
        !cache.get(googleSource.id, a, t).$1) {
      songs.add(SourceCache.songKey(a, t));
    }
  }
  return RaceEstimate(tracks, songs.length);
}

/// Puts a race's [result] on [trackId] by the DJ's rules: genre and year
/// replace what is there; artist and title only where the match is sure (the
/// race leaves the others out); an album fills an empty one. Every change is
/// listed under Changes and can be undone. Returns how many were applied.
int applyRace(Catalogue cat, int trackId, RaceResult result, ApplyMode mode) {
  if (result.winner == null) return 0;
  final now = cat.db.select(
    'SELECT COALESCE(u.album, t.album) AS album, COALESCE(u.genre, t.genre) AS genre '
    'FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
    [trackId],
  ).firstOrNull;
  bool has(String f) => '${now?[f] ?? ''}'.trim().isNotEmpty;
  var n = 0;
  for (final MapEntry(key: field, :value) in result.values.entries) {
    if (field == 'album' && has('album')) continue;
    if (result.fillOnly.contains(field) && has(field)) continue;
    n += suggestAndApply(
      cat,
      trackId,
      {field: value},
      source: result.from[field]!,
      evidence:
          'Same song at ${(result.confidence * 100).round()}%. '
          '${result.winner} answered first.',
      confidence: result.confidence,
      mode: mode,
      vetted: true,
    );
  }
  return n;
}

/// One track's facts the stages pass along.
class _Track {
  _Track(Map<String, Object?> r)
    : id = r['id'] as int,
      path = r['path'] as String,
      fileName = r['file_name'] as String,
      durationMs = r['duration_ms'] as int?,
      sha = r['audio_sha256'] as String?,
      artist = '${r['artist'] ?? ''}'.trim(),
      title = '${r['title'] ?? ''}'.trim(),
      album = '${r['album'] ?? ''}'.trim(),
      genre = r['genre'] as String?;
  final int id;
  final String path, fileName, artist, title, album;
  final String? genre;
  final int? durationMs;
  String? sha;
  CloudAnalysis? audio;

  String get metadataText => [
    if (artist.isNotEmpty) artist,
    if (title.isNotEmpty) title,
    ?genre,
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
        'COALESCE(u.album, t.album) AS album, COALESCE(u.genre, t.genre) AS genre '
        'FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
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
/// 2. **Tag race**: every switched-on tag source asked at once per track
///    (tag_race.dart); results are applied as they arrive.
/// 3. **Gemini Brain**: snippet → gemini-3.8-flash for energy, mood and
///    cues, and gemini-embedding-2 vectors. Runs alongside the race.
/// 4. **Clerk**: applied changes into the files and Serato, cover art and
///    the fake-bitrate check.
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
    final secrets = makeSecrets();
    final geminiKey = serviceEnabled(cat, 'gemini')
        ? secrets.get('gemini')
        : null;
    final online = makeOnline();
    final race = TagRace.forCatalogue(cat, online, secrets);
    // Serato's BPM and key, for every track that has none yet
    final (fromSerato, _) = syncSeratoAnalysis(
      cat,
      plan.seratoDirs,
      ids: plan.scope == 'new'
          ? _ids(
              cat,
              'COALESCE(u.bpm, t.bpm_tag) IS NULL OR '
              'COALESCE(u.musical_key, t.key_tag) IS NULL',
            )
          : analyseScope(cat, plan.scope, plan.ids),
    );
    if (fromSerato > 0) steps.add('Serato BPM/key for $fromSerato track(s)');
    final ids = analyseScope(
      cat,
      plan.scope,
      plan.ids,
      listen: geminiKey != null,
      race: !race.isEmpty,
    );
    if (ids.isEmpty && fromSerato == 0) {
      const m = 'Nothing to do: every track is analysed and checked.';
      ctx
        ..message = m
        ..result = {'summary': m};
      return;
    }
    final gemini = geminiKey == null
        ? null
        : (makeGemini ?? (k) => GeminiCloudService(k))(geminiKey);
    final wantVectors = (cat.getSetting('cloud_embeddings') ?? '1') == '1';
    final mode = ApplyMode.of(cat);
    final cache = CloudCache(cat);
    final vectors = EmbeddingStore(cat);

    // ---------------------------------------------------------------- Scout
    ctx.message = '[1/4] Scout: reading file names…';
    final named = fillFromNames(cat, ids);
    if (named > 0) steps.add('$named field(s) filled from file names');
    final fixed = autopilotLocalFixes(cat);
    if (fixed > 0) steps.add('Autopilot fixed $fixed empty field(s) offline');
    if (await ctx.checkpoint()) return;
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
    final metaIds = race.isEmpty
        ? const <int>{}
        : metadataScope(cat, plan.scope, ids).toSet();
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

    if (race.isEmpty) {
      steps.add('no tag sources are on (turn them on on the Analyse page)');
    }

    // -------------------------------------------- Tag race and Gemini Brain
    // They run side by side, so the run takes about as long as its slower
    // half.
    final heardShas = <String>{};
    var analysed = 0, embedded = 0, listened = 0;
    var raced = 0, tagged = 0, waiting = 0, applied = 0, suggested = 0;
    // one request per distinct audio: copies of a file share the answer
    final bySha = <String, List<_Track>>{};
    for (final t in tracks) {
      if (t.sha != null) (bySha[t.sha!] ??= []).add(t);
    }
    final audioShas = {for (final t in needAudio) t.sha!};
    final vectorIds = {for (final t in needVector) t.id};
    final vectorShas = {for (final t in needVector) t.sha!};
    final work = [
      if (gemini != null)
        for (final MapEntry(key: sha, value: group) in bySha.entries)
          if (audioShas.contains(sha) || vectorShas.contains(sha)) group.first,
    ];
    ctx
      ..total = work.length + needMeta.length
      ..progressTo(0);
    void show() {
      final racing = raced < needMeta.length;
      ctx.message =
          '[${racing ? 2 : 3}/4] ${racing ? 'Tag race' : 'Gemini Brain'}: '
          '${[if (needMeta.isNotEmpty) 'looked up $raced of ${needMeta.length}', if (work.isNotEmpty) 'heard $listened of ${work.length}'].join(' · ')}';
    }

    Future<void> racing() => race.all(needMeta, ctx.checkpoint, (t) async {
      try {
        final r = await race.lookup(
          t.artist,
          t.title,
          wantAlbum: t.album.isEmpty,
          fileName: p.basenameWithoutExtension(t.fileName),
        );
        final before = _pending(cat, t.id);
        applied += applyRace(cat, t.id, r, mode);
        suggested += _pending(cat, t.id) - before;
        if (r.winner != null) tagged++;
        // a track nobody could be asked about is tried again next time
        if (r.lookedUp) {
          cat.db.execute(
            'INSERT OR REPLACE INTO catalog_checked (track_id, checked_at) VALUES (?,?)',
            [t.id, nowMs()],
          );
        }
        if (r.retryLater) waiting++;
        ctx.tick();
      } on Object catch (e) {
        note(e);
        ctx.tick(ok: false);
      }
      raced++;
      show();
    });

    Future<void> brain() async {
      if (gemini == null || work.isEmpty) return;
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
        }
      }

      {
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

      steps.add(
        'Gemini heard $analysed track(s)'
        '${embedded > 0 ? ' and made $embedded sound-alike vector(s)' : ''}'
        ', up to ${listenLimit.width} at once'
        '${listenLimit.throttled > 0 ? ' (slowed down ${listenLimit.throttled}× for the key\'s quota)' : ''}',
      );
    }

    show();
    await Future.wait([racing(), brain()]);
    race.close(cat);
    if (await ctx.checkpoint()) return;
    race.stopped.forEach((id, why) => note('${sourceName(id)}: $why'));
    if (needMeta.isNotEmpty) {
      steps.add(
        'the tag sources found $tagged of ${needMeta.length} track(s)'
        '${race.summary.isEmpty ? '' : ' (${race.summary})'}'
        '${waiting > 0 ? '; $waiting could not be searched on Google and will be tried again next run' : ''}',
      );
    }

    // ---------------------------------------------------------------- Clerk
    ctx.message = '[4/4] Clerk: filing what Gemini heard…';
    for (final t in tracks) {
      if (t.audio != null && heardShas.contains(t.sha)) {
        cache.applyTo(t.id, t.audio!);
      }
    }
    if (tagged > 0) {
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
    // cover art for files with none
    if (autoCoverArtOn(cat) && !ctx.cancelled) {
      final writer = SafeWriteService(cat, plan.dataDir);
      final due = writer.enabled ? coverArtDue(cat, ids) : const <int>[];
      if (due.isNotEmpty) {
        ctx.message = '[4/4] Clerk: adding cover art…';
        final covers = TagRace.forCatalogue(cat, online, secrets);
        final art = await addMissingCovers(
          cat,
          online,
          writer,
          due,
          race: covers,
        );
        covers.close(cat);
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
      'raced': raced,
      'tagged': tagged,
      'sources': {for (final e in race.stats.entries) e.key: e.value.toJson()},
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
