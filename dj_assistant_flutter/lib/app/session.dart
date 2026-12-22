import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/analysis_store.dart';
import '../core/autoprep.dart';
import '../core/catalogue.dart';
import '../core/cloud_cache.dart';
import '../core/embeddings.dart';
import '../core/crates.dart';
import '../core/dj_export.dart';
import '../core/file_ops.dart';
import '../core/file_sync.dart';
import '../core/health.dart';
import '../core/jobs.dart';
import '../core/library.dart';
import '../core/paths.dart';
import '../core/removal.dart';
import '../core/roots.dart';
import '../core/safe_write.dart';
import '../core/scanner.dart';
import '../core/serato.dart';
import '../core/serato_backup.dart';
import '../core/serato_library.dart';
import '../core/settings.dart';
import '../core/suggestions.dart';
import '../core/templates.dart';
import '../core/watcher.dart';
import '../online/credentials.dart';
import '../online/http_online.dart';
import '../online/online.dart';
import '../services/cloud/audio_snippet_service.dart';
import '../services/cloud/cloud_crew.dart';
import '../services/cloud/cover_art.dart';
import '../services/cloud/transcode_check.dart';
import '../services/cloud/gemini_cloud_service.dart';
import '../services/cloud/playlists.dart';
import '../services/files/file_tools.dart';

/// Builds the online implementation inside a job's isolate (top-level, so it
/// can be sent there).
Online defaultOnline() => HttpOnline();

/// Builds the Gemini client inside a job's isolate.
GeminiCloud defaultGemini(String apiKey) => GeminiCloudService(apiKey);

/// Builds the snippet slicer inside a job's isolate.
SnippetSource defaultSnippets() => AudioSnippetService();

/// One open catalogue (one DJ account) with every service on it.
class AppSession {
  AppSession({
    required this.dbPath,
    Online? online,
    Secrets? secrets,
    JobsController? jobs,
    this.onlineFactory = defaultOnline,
    this.geminiFactory = defaultGemini,
    this.snippetFactory = defaultSnippets,
  }) : cat = Catalogue.open(dbPath),
       online = online ?? HttpOnline(),
       secrets = secrets ?? platformSecrets(),
       jobs = jobs ?? JobsController() {
    forgetRetiredServices(cat, this.secrets);
    FileOps(cat).recover();
    scan = ScanService(dbPath);
    _scanSub = scan.progress.listen((s) => lastScan = s);
  }

  final String dbPath;
  final Catalogue cat;
  final Online online;
  final Secrets secrets;
  final JobsController jobs;

  /// Makes an [Online] inside background isolates.
  final Online Function() onlineFactory;

  /// Makes the Gemini client (in background isolates too).
  final GeminiCloud Function(String apiKey) geminiFactory;

  /// Makes the ffmpeg snippet slicer (in background isolates).
  final SnippetSource Function() snippetFactory;

  /// A Gemini client for the Assistant and Discovery, or null while Gemini
  /// is off or has no key.
  GeminiCloud? get gemini {
    if (!serviceEnabled(cat, 'gemini')) return null;
    final k = secrets.get('gemini');
    return k == null ? null : geminiFactory(k);
  }

  late final ScanService scan;
  ScanProgress? lastScan;
  StreamSubscription<ScanProgress>? _scanSub;

  /// The account's data folder.
  String get dataDir => p.dirname(dbPath);

  late final library = LibraryService(cat);
  late final roots = RootsService(cat);
  late final crates = CratesService(cat);
  late final templates = TemplatesService(cat);
  late final health = HealthService(cat);
  late final suggestions = SuggestionsService(cat);
  late final analysis = AnalysisStore(cat);
  late final settings = SettingsService(cat, secrets);
  late final safeWrite = SafeWriteService(cat, dataDir);
  late final djExport = DjExportService(cat);
  late final serato = SeratoService(cat);
  late final removal = RemovalService(cat);
  late final cloudCache = CloudCache(cat);
  late final embeddings = EmbeddingStore(cat);
  late final watcher = FolderWatcher(cat);

  /// The `_Serato_` folders used: the one chosen in Settings, else every one
  /// found on this computer.
  List<String> get seratoDirs {
    final chosen = cat.getSetting('serato_dir') ?? '';
    if (chosen.isNotEmpty && Directory(chosen).existsSync()) return [chosen];
    return SeratoLibrary.find();
  }

  /// Playlist and album links turned into crates (and Serato crates, unless
  /// `playlist_to_serato` is off).
  late final playlists = PlaylistCrates(
    cat,
    serato: () => (cat.getSetting('playlist_to_serato') ?? '1') == '1'
        ? seratoLibrary
        : null,
  );

  /// Reads a Spotify / YouTube / YouTube Music link and makes its crates.
  Future<PlaylistSync> importPlaylist(String link) =>
      playlists.importLink(link, online, secrets, gemini: gemini);

  /// After new music arrives: playlists missing songs are matched again
  /// (no request to Spotify or YouTube), and once a day every saved link is
  /// read again so songs added to the playlist are picked up.
  Future<String?> autoPlaylists() async {
    if (playlists.list().isEmpty) return null;
    final notes = <String>[];
    final last = int.tryParse(cat.getSetting('playlists_refreshed_at') ?? '');
    if (last == null || nowMs() - last > 24 * 3600 * 1000) {
      cat.setSetting('playlists_refreshed_at', '${nowMs()}');
      final (done, errors) = await playlists.refreshAll(
        online,
        secrets,
        gemini: gemini,
      );
      notes
        ..addAll([
          for (final d in done)
            if (d.added > 0) d.summary,
        ])
        ..addAll(errors.take(3));
    } else {
      for (final d in await playlists.rematchAll(gemini: gemini)) {
        if (d.added > 0) notes.add(d.summary);
      }
    }
    return notes.isEmpty ? null : notes.join('\n');
  }

  /// ZIP backups taken before every change to Serato's files.
  late final seratoBackups = SeratoBackups(p.join(dataDir, 'serato_backups'));

  /// [dir] as a Serato library whose changes are checked and backed up.
  SeratoLibrary seratoLibraryFor(String dir) =>
      SeratoLibrary(dir, backups: seratoBackups);

  /// The `_Serato_` folder crates are managed in (the first one found).
  SeratoLibrary? get seratoLibrary {
    final d = seratoDirs;
    return d.isEmpty ? null : seratoLibraryFor(d.first);
  }

  /// Starts a background job without waiting for it; errors land in its state.
  Map<String, Object?> _launch(String kind, JobBody body) {
    if (jobs.running('files')) {
      throw FileOpException(
        'A file tool is working on your music. Try again when it is done.',
      );
    }
    unawaited(jobs.start(kind, body).then((_) {}, onError: (Object _) {}));
    return {'started': kind};
  }

  Map<String, Object?> startScan({List<int>? rootIds}) {
    // a scan would take files that are moving right now for missing ones
    if (jobs.running('files')) {
      throw FileOpException('A file tool is working. Scan when it is done.');
    }
    unawaited(
      scan.start(rootIds: rootIds).then((_) => _afterScan(), onError: (_) {}),
    );
    return {'started': 'scan'};
  }

  void _afterScan() {
    if (autoPrepEnabled(cat)) runAnalyse();
    unawaited(autoPlaylists().then((_) {}, onError: (Object _) {}));
  }

  /// Music dropped onto the window: folders, and the folders of dropped
  /// files, become library folders (nothing is copied). Then they are scanned
  /// and, with auto-analyse on, analysed and tagged at once.
  Future<String> importMusic(List<String> paths) async {
    if (jobs.running('files')) {
      return 'A file tool is working. Try again when it is done.';
    }
    final folders = <String>{
      for (final x in paths)
        FileSystemEntity.isDirectorySync(x) ? x : p.dirname(x),
    };
    final rootIds = <int>{};
    final notes = <String>[];
    var added = 0;
    for (final f in folders) {
      try {
        rootIds.add(roots.add(f).id);
        added++;
      } on Exception catch (e) {
        // already a library folder (or inside one): just scan it
        final k = pathKey(f);
        final r = roots
            .list()
            .where(
              (r) => pathKey(r.path) == k || keyIsWithin(k, pathKey(r.path)),
            )
            .firstOrNull;
        if (r != null) {
          rootIds.add(r.id);
        } else {
          notes.add('$e');
        }
      }
    }
    if (rootIds.isEmpty) {
      return notes.isEmpty ? 'Nothing to add.' : notes.join(' · ');
    }
    try {
      await scan.start(rootIds: rootIds.toList());
    } on StateError {
      return 'A scan is already running; try again when it finishes.';
    }
    final prep = autoPrepEnabled(cat);
    if (prep) runAnalyse();
    return [
      if (added > 0) 'Added ${added == 1 ? 'a folder' : '$added folders'}',
      prep
          ? 'analysing and tagging the new songs now'
          : 'Auto-analyse is off, so press Analyse when ready',
      ...notes.take(3),
    ].join('; ');
  }

  /// The Analyse button: the Cloud Analysis crew (Scout, Tag race, Gemini
  /// Brain, Clerk) on new and incomplete tracks, every track, or [ids].
  /// After scans it runs on new and incomplete tracks by itself.
  Map<String, Object?> runAnalyse({String scope = 'new', List<int>? ids}) {
    final store = secrets is MemorySecrets ? secrets : null;
    return _launch(
      'online',
      cloudCrewJob(
        CrewPlan(
          dbPath: dbPath,
          dataDir: dataDir,
          scope: scope,
          ids: ids,
          seratoDirs: seratoDirs,
        ),
        makeOnline: onlineFactory,
        makeSecrets: () => store ?? platformSecrets(),
        makeGemini: geminiFactory,
        makeSnippets: snippetFactory,
      ),
    );
  }

  /// Adds the release cover to every file in the library that has none.
  Map<String, Object?> startCoverArt() {
    final store = secrets is MemorySecrets ? secrets : null;
    return _launch(
      'cover_art',
      coverArtJob(
        dbPath,
        dataDir,
        makeOnline: onlineFactory,
        makeSecrets: () => store ?? platformSecrets(),
      ),
    );
  }

  /// Checks every song for fake bitrates (upscaled files), in the background.
  Map<String, Object?> startTranscodeCheck() =>
      _launch('transcode_check', transcodeCheckJob(dbPath));

  /// Writes queued catalogue changes into the music files (write-through,
  /// file_sync.dart), in the background. No-op when nothing is queued.
  Map<String, Object?>? startFileSync() {
    if (!fileSyncOn(cat) ||
        jobs.running('file_sync') ||
        jobs.running('files') ||
        jobs.running('online')) {
      return null;
    }
    if (fileSyncQueued(cat) == 0) return null;
    return _launch(
      'file_sync',
      fileSyncJob(dbPath, dataDir, seratoDirs: seratoDirs),
    );
  }

  // ------------------------------------------------------------- file tools

  /// True while something else reads or writes music files, so the file
  /// tools have to wait (they never move a file under another job).
  bool get filesBusy =>
      scan.isRunning ||
      const [
        'files',
        'online',
        'file_sync',
        'cover_art',
        'transcode_check',
      ].any(jobs.running);

  DateTime _relinked = DateTime(0);

  /// Lets Serato follow files that moved, once Serato DJ is closed. Tried
  /// again every minute while something is waiting.
  void startRelink() {
    if (seratoDirs.isEmpty ||
        DateTime.now().difference(_relinked).inSeconds < 60 ||
        filesBusy ||
        jobs.running('serato_relink') ||
        seratoRelinksQueued(cat) == 0) {
      return;
    }
    _relinked = DateTime.now();
    final db = dbPath, dirs = seratoDirs;
    final backups = p.join(dataDir, 'serato_backups');
    _launch('serato_relink', relinkJob(db, dirs, backups));
  }

  Future<T> _files<T>(JobBody body) async {
    if (filesBusy) {
      throw FileOpException(
        'Another task is using your music files. Try again when it has finished, or stop it.',
      );
    }
    final st = await jobs.start('files', body);
    if (st.state == 'failed') {
      throw FileOpException(st.message ?? 'It did not work.');
    }
    if (st.result is! T) throw FileOpException('Stopped. Nothing was changed.');
    if (st.state == 'cancelled' && T == FilePlan) {
      throw FileOpException('Stopped. Nothing was changed.');
    }
    return st.result as T;
  }

  /// Works out what a file tool would do. Nothing is changed.
  Future<FilePlan> planFiles(PlanRequest request) {
    final store = secrets is MemorySecrets ? secrets : null;
    return _files(
      planJob(
        dbPath,
        request,
        makeSecrets: () => store ?? platformSecrets(),
        makeGemini: geminiFactory,
      ),
    );
  }

  /// Carries out the ticked steps of [plan]. New files are scanned and,
  /// with auto-analyse on, tagged.
  Future<FileToolResult> runFiles(FilePlan plan) async {
    final r = await _files<FileToolResult>(
      fileToolJob(dbPath, dataDir, plan, seratoDirs: seratoDirs),
    );
    if (plan.tool == FileTool.import || plan.tool == FileTool.convert) {
      await _rescan({for (final s in plan.chosen) s.base});
    }
    if (plan.tool == FileTool.import && autoPrepEnabled(cat)) {
      if (!jobs.running('online')) runAnalyse();
    }
    return r;
  }

  /// Undoes a run of a file tool. Returns what to tell the DJ.
  Future<String> undoFiles(int batch) async {
    final tool = FileOps(cat)
        .batches()
        .where((b) => b.id == batch)
        .firstOrNull
        ?.tool;
    await _files<Object?>(
      undoFilesJob(dbPath, dataDir, batch, seratoDirs: seratoDirs),
    );
    final said = jobs.status('files').message ?? 'Undone.';
    if (tool == FileTool.convert.id) await _rescan(null);
    return said;
  }

  /// Deletes the trashed files of [batch] (or all) for good.
  Future<String> emptyTrash([int? batch]) async {
    await _files<Object?>(emptyTrashJob(dbPath, batch));
    return jobs.status('files').message ?? 'The trash is empty.';
  }

  /// Scans the library folders holding [bases] (all of them when null).
  Future<void> _rescan(Set<String>? bases) async {
    final ids = [
      for (final r in roots.list())
        if (bases == null ||
            bases.any((b) => keyIsWithin(pathKey(b), pathKey(r.path))))
          r.id,
    ];
    if (ids.isEmpty || scan.isRunning) return;
    await scan.start(rootIds: ids);
  }

  bool _closed = false;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _scanSub?.cancel();
    watcher.stop();
    scan.cancel();
    await jobs.shutdown();
    cat.close();
  }
}
