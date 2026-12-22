import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/catalogue.dart';
import '../../core/file_names.dart';
import '../../core/file_ops.dart';
import '../../core/genres.dart';
import '../../core/jobs.dart';
import '../../core/name_duplicates.dart';
import '../../core/paths.dart';
import '../../core/serato_cues.dart';
import '../../core/serato_library.dart';
import '../../core/suggestions.dart';
import '../../core/tags.dart';
import '../../online/online.dart';
import '../cloud/audio_snippet_service.dart';
import '../cloud/gemini_cloud_service.dart';

/// The six file tools. Each first makes a [FilePlan] (nothing is touched),
/// the DJ looks it over and unticks what should stay, and only then is the
/// plan carried out by [fileToolJob]. The rules follow CrateMate (MIT).
enum FileTool {
  import(
    'import',
    'Import music',
    'Copies music into your library folder with clean names, then looks up its tags. The originals are never touched.',
  ),
  cleanSource(
    'clean',
    'Clean up source folder',
    'Finds files in a downloads folder that are already in your library, and moves them to the trash.',
  ),
  duplicates(
    'dedup',
    'Remove duplicates',
    'Keeps the best copy of each song and moves the others to the trash. Crates get the copy that stays.',
  ),
  rename(
    'rename',
    'Batch rename',
    'Gives files clean “Artist - Title (Mix)” names. Serato and your crates follow.',
  ),
  genreFolders(
    'folders',
    'Genre folders',
    'Sorts your library into one folder per genre. Serato and your crates follow.',
  ),
  convert(
    'convert',
    'Convert FLAC to MP3',
    'Makes 320 kbps MP3s from FLAC files, keeping tags and covers. The FLACs go to the trash.',
  );

  const FileTool(this.id, this.title, this.what);
  final String id, title, what;

  /// Does it change files already in the library (or in Serato)?
  bool get movesFiles => this != import;
}

/// One planned change to one file.
class FileStep {
  FileStep({
    required this.from,
    this.to,
    this.base = '',
    this.trackId,
    this.keeper,
    this.keeperId,
    this.artist,
    this.title,
    this.group,
    this.note,
    this.warning,
    this.size = 0,
    this.on = true,
  });
  final String from;

  /// Where the file goes; null when it goes to the trash.
  final String? to;

  /// The library or source folder whose trash is used.
  final String base;
  final int? trackId;

  /// The copy that stays (duplicates, source files already imported).
  final String? keeper;
  final int? keeperId;

  /// Tags to set along with the new name.
  final String? artist, title;

  /// Heading the preview lists it under.
  final String? group;
  final String? note, warning;
  final int size;

  /// Ticked in the preview.
  bool on;
}

class FilePlan {
  FilePlan(this.tool, this.steps, {this.notes = const [], this.keep = false});
  final FileTool tool;
  final List<FileStep> steps;

  /// What was left out, and why.
  final List<String> notes;

  /// Convert: keep the FLACs next to the MP3s.
  final bool keep;

  Iterable<FileStep> get chosen => steps.where((s) => s.on);
  int get bytes => chosen.fold(0, (n, s) => n + s.size);
}

const _music = {
  'mp3',
  'flac',
  'wav',
  'aif',
  'aiff',
  'm4a',
  'aac',
  'ogg',
  'opus',
  'wma',
  'alac',
};

String _ext(String path) =>
    p.extension(path).replaceFirst('.', '').toLowerCase();

/// Every music file under [dir], sorted. Links and the trash are skipped.
List<String> musicFilesIn(String dir) {
  final out = <String>[];
  final dirs = [dir];
  while (dirs.isNotEmpty) {
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(dirs.removeLast()).listSync(followLinks: false);
    } on FileSystemException {
      continue; // no access: skipped
    }
    for (final e in entries) {
      final name = p.basename(e.path);
      if (e is Directory) {
        if (name != trashFolder) dirs.add(e.path);
      } else if (e is File &&
          !name.startsWith('.') &&
          _music.contains(_ext(e.path))) {
        out.add(e.path);
      }
    }
  }
  return out..sort();
}

class _Lib {
  _Lib(Map<String, Object?> r)
    : id = r['id'] as int,
      path = r['path'] as String,
      root = r['root'] as String,
      artist = '${r['artist'] ?? ''}'.trim(),
      title = '${r['title'] ?? ''}'.trim(),
      album = '${r['album'] ?? ''}'.trim(),
      genre = r['genre'] as String?,
      size = r['file_size'] as int,
      bitrate = r['bitrate_kbps'] as int? ?? 0,
      durationMs = r['duration_ms'] as int?;
  final int id;
  final String path, root, artist, title, album;
  final String? genre;
  final int size, bitrate;
  final int? durationMs;
}

/// The library's present music files in folders that are connected, with
/// the DJ's own values.
List<_Lib> _library(Catalogue cat, [Set<int>? ids]) => [
  for (final r in cat.db.select(
    'SELECT t.id, t.path, r.path AS root, COALESCE(u.artist, t.artist) AS artist, '
    'COALESCE(u.title, t.title) AS title, COALESCE(u.genre, t.genre) AS genre, '
    'COALESCE(u.album, t.album) AS album, '
    't.file_size, t.bitrate_kbps, t.duration_ms FROM tracks t '
    'JOIN library_roots r ON r.id=t.root_id '
    'LEFT JOIN track_user u ON u.track_id=t.id '
    "WHERE t.presence='present' AND r.status='online' "
    "AND COALESCE(t.media_kind,'audio')<>'video' ORDER BY t.path_key",
  ))
    if (ids == null || ids.contains(r['id'])) _Lib(Map.of(r)),
];

/// Lower is better: lossless first, then the better lossy formats.
int _formatRank(String path) => switch (_ext(path)) {
  'flac' || 'alac' => 0,
  'aif' || 'aiff' || 'wav' => 1,
  'm4a' || 'aac' => 2,
  'mp3' => 3,
  _ => 4,
};

/// Artist and title of a file outside the library: its tags when it has
/// both, else its name.
(String, String) _identify(String path) {
  try {
    final m = readMediaMeta(path);
    final a = m.artist?.trim() ?? '', t = m.title?.trim() ?? '';
    if (a.isNotEmpty && t.isNotEmpty) return (a, t);
  } on Object {
    // unreadable tags: the name still counts
  }
  final n = parseFileName(p.basenameWithoutExtension(path));
  return n == null ? ('', '') : (n.artist, n.title);
}

typedef _Key = (String, String, String);
bool _usable(_Key k) => k.$1.isNotEmpty && k.$2.isNotEmpty;

/// Library songs by name, the best copy of each.
Map<_Key, _Lib> _byName(Iterable<_Lib> library) {
  final out = <_Key, _Lib>{};
  for (final t in library) {
    final (a, ti) = t.artist.isNotEmpty && t.title.isNotEmpty
        ? (t.artist, t.title)
        : _identifyName(t.path);
    final k = nameKey(a, ti);
    if (!_usable(k)) continue;
    final had = out[k];
    if (had == null || _better(t, had) < 0) out[k] = t;
  }
  return out;
}

(String, String) _identifyName(String path) {
  final n = parseFileName(p.basenameWithoutExtension(path));
  return n == null ? ('', '') : (n.artist, n.title);
}

/// "Song (copy).mp3", "Song (1).mp3", "Copy of Song.mp3".
final _copyName = RegExp(r'\bcop(y|ies)\b|\(\d\)\.\w+$', caseSensitive: false);

/// Titles many albums have, so the same name is often another track.
const _common = {'intro', 'outro', 'interlude', 'skit', 'prelude', 'untitled'};

int _better(_Lib a, _Lib b) {
  var c = _formatRank(a.path).compareTo(_formatRank(b.path));
  if (c == 0) c = b.bitrate.compareTo(a.bitrate);
  // a file already sorted into a folder beats one loose in the library
  int loose(_Lib t) => pathKey(p.dirname(t.path)) == pathKey(t.root) ? 1 : 0;
  if (c == 0) c = loose(a).compareTo(loose(b));
  int copy(_Lib t) => _copyName.hasMatch(t.path) ? 1 : 0;
  if (c == 0) c = copy(a).compareTo(copy(b));
  if (c == 0) c = b.size.compareTo(a.size);
  return c != 0 ? c : a.path.length.compareTo(b.path.length);
}

String _count(int n, String one, String many) => '$n ${n == 1 ? one : many}';

/// Reads messy [names] with Gemini, a batch at a time. A failed batch
/// leaves its names to the built-in reader.
Future<Map<String, FixedName>> _askNames(
  GeminiCloud gemini,
  List<String> names,
  JobProgress ctx,
  List<String> notes,
) async {
  final out = <String, FixedName>{};
  ctx.total = names.length;
  for (var i = 0; i < names.length; i += nameBatchSize) {
    if (await ctx.checkpoint()) break;
    final batch = names.skip(i).take(nameBatchSize).toList();
    ctx.message = 'Gemini reads ${i + batch.length} of ${names.length} names…';
    try {
      final r = await gemini.fixNames(batch);
      for (final (j, n) in r.indexed) {
        if (n != null) out[batch[j]] = n;
      }
    } on Object catch (e) {
      notes.add('Gemini could not read some names: $e');
      break; // the same error would come back for every batch
    }
    for (final _ in batch) {
      ctx.tick();
    }
  }
  return out;
}

/// "Title (Mix)" from Gemini's answer.
String _fullTitle(FixedName n) =>
    n.mix.isEmpty ? n.title : '${n.title} (${n.mix})';

// ------------------------------------------------------------------ planning

/// Files in [source] to copy into library folder [root].
Future<FilePlan> planImport(
  Catalogue cat,
  String source,
  String root,
  JobProgress ctx, {
  GeminiCloud? gemini,
}) async {
  if (keyIsWithin(pathKey(source), pathKey(root))) {
    throw FileOpException(
      'That folder is already part of your library folder. Choose the folder '
      'your new music is in.',
    );
  }
  final roots = [
    for (final r in cat.db.select('SELECT path_key FROM library_roots'))
      r['path_key'] as String,
  ];
  final files = [
    for (final f in musicFilesIn(source))
      if (!roots.any((r) => keyIsWithin(pathKey(f), r))) f,
  ];
  final notes = <String>[];
  final known = _byName(_library(cat));
  final names = gemini == null
      ? const <String, FixedName>{}
      : await _askNames(
          gemini,
          [
            for (final f in files)
              if (_needsReading(f)) p.basenameWithoutExtension(f),
          ],
          ctx,
          notes,
        );
  ctx.total = files.length;
  final steps = <FileStep>[];
  final taken = <String>{};
  var have = 0;
  for (final f in files) {
    if (await ctx.checkpoint()) break;
    ctx.message = 'Checking ${p.basename(f)}';
    var (artist, title) = _identify(f);
    if (names[p.basenameWithoutExtension(f)] case final n?) {
      artist = n.artist.isEmpty ? artist : n.artist;
      title = _fullTitle(n);
    }
    ctx.tick();
    final key = nameKey(artist, title);
    if (_usable(key) && known.containsKey(key)) {
      have++;
      continue;
    }
    final dir = p.join(root, p.relative(p.dirname(f), from: source));
    final ext = p.extension(f).toLowerCase();
    final to = p.normalize(
      p.join(
        dir,
        libraryFileName(artist, title, ext, dir: dir) ?? p.basename(f),
      ),
    );
    if (File(to).existsSync() || !taken.add(pathKey(to))) {
      have++;
      continue;
    }
    steps.add(
      FileStep(
        from: f,
        to: to,
        base: root,
        artist: artist.isEmpty ? null : artist,
        title: title.isEmpty ? null : title,
        group: p.relative(p.dirname(f), from: source),
        note: title.isEmpty
            ? 'The name could not be read; copied as it is.'
            : null,
        size: File(f).lengthSync(),
      ),
    );
  }
  if (have > 0) {
    notes.add(
      '${_count(have, 'file is', 'files are')} already in your library and left out.',
    );
  }
  return FilePlan(FileTool.import, steps, notes: notes);
}

/// Does the file need its name read (no artist or title in its tags)?
bool _needsReading(String path) {
  try {
    final m = readMediaMeta(path);
    return (m.artist?.trim() ?? '').isEmpty || (m.title?.trim() ?? '').isEmpty;
  } on Object {
    return true;
  }
}

/// Files in [source] that the library already holds.
Future<FilePlan> planCleanSource(
  Catalogue cat,
  String source,
  JobProgress ctx,
) async {
  final roots = [
    for (final r in cat.db.select('SELECT path_key FROM library_roots'))
      r['path_key'] as String,
  ];
  if (roots.any((r) => keyIsWithin(pathKey(source), r))) {
    throw FileOpException(
      'That folder is part of your library, so it is not cleaned. Choose the '
      'folder your downloads are in.',
    );
  }
  final files = [
    for (final f in musicFilesIn(source))
      if (!roots.any((r) => keyIsWithin(pathKey(f), r))) f,
  ];
  final known = _byName(_library(cat));
  ctx.total = files.length;
  final steps = <FileStep>[];
  for (final f in files) {
    if (await ctx.checkpoint()) break;
    ctx
      ..message = 'Checking ${p.basename(f)}'
      ..tick();
    final (a, t) = _identify(f);
    final key = nameKey(a, t);
    final mine = _usable(key) ? known[key] : null;
    if (mine == null || !File(mine.path).existsSync()) continue;
    final better = _formatRank(f) < _formatRank(mine.path);
    int? ms;
    try {
      ms = readMediaMeta(f).durationMs;
    } on Object {
      ms = null;
    }
    final longer = _lengthsDiffer(ms, mine.durationMs);
    steps.add(
      FileStep(
        from: f,
        base: source,
        keeper: mine.path,
        keeperId: mine.id,
        note: 'In your library: ${p.basename(mine.path)}',
        warning: better
            ? 'This file is ${_ext(f).toUpperCase()}, better than the ${_ext(mine.path).toUpperCase()} in your library.'
            : longer
            ? 'The two files differ in length.'
            : null,
        size: File(f).lengthSync(),
        on: !better && !longer,
      ),
    );
  }
  return FilePlan(
    FileTool.cleanSource,
    steps,
    notes: [
      '${_count(files.length, 'file', 'files')} checked. Files that are not in your library are left alone.',
    ],
  );
}

/// More than 8 seconds apart, or a tenth of a short track.
bool _lengthsDiffer(int? a, int? b) {
  if (a == null || b == null) return false;
  final off = (a - b).abs();
  return off > 8000 || (off > 1000 && off * 10 > a);
}

/// All but the best copy of each song.
Future<FilePlan> planDuplicates(Catalogue cat, JobProgress ctx) async {
  final library = _library(cat);
  ctx.message = 'Comparing ${library.length} songs…';
  final byId = {for (final t in library) t.id: t};
  final groups = findNameDuplicates([
    for (final t in library)
      if (t.artist.isNotEmpty && t.title.isNotEmpty) (t.id, t.artist, t.title),
  ]);
  final steps = <FileStep>[];
  for (final g in groups) {
    final copies = [for (final id in g.ids) byId[id]!]..sort(_better);
    final keep = copies.first;
    if (!File(keep.path).existsSync()) continue;
    for (final t in copies.skip(1)) {
      final differ = _lengthsDiffer(t.durationMs, keep.durationMs);
      // "Intro" of an album not known to be the same one
      final otherAlbum =
          _common.contains(t.title.toLowerCase()) &&
          (t.album.isEmpty ||
              t.album.toLowerCase() != keep.album.toLowerCase());
      steps.add(
        FileStep(
          from: t.path,
          base: t.root,
          trackId: t.id,
          keeper: keep.path,
          keeperId: keep.id,
          group: '${keep.artist} – ${keep.title}',
          note:
              'Keeps ${_ext(keep.path).toUpperCase()}'
              '${keep.bitrate > 0 && _formatRank(keep.path) > 1 ? ' ${keep.bitrate} kbps' : ''}'
              ': ${p.relative(keep.path, from: keep.root)}',
          warning: differ
              ? 'The two files differ in length.'
              : g.fuzzy
              ? 'The names are only similar. Listen before you tick it.'
              : otherAlbum
              ? 'Many albums have a track with this name. It may be another one.'
              : null,
          size: t.size,
          on: !differ && !g.fuzzy && !otherAlbum,
        ),
      );
    }
  }
  return FilePlan(
    FileTool.duplicates,
    steps,
    notes: const [
      'Remixes, edits, extended and clean versions count as different songs.',
    ],
  );
}

/// Clean names for [ids] (or every track): read by Gemini from the file
/// name, or built from the artist and title already in the library.
Future<FilePlan> planRename(
  Catalogue cat,
  JobProgress ctx, {
  Set<int>? ids,
  GeminiCloud? gemini,
}) async {
  final library = _library(cat, ids);
  final notes = <String>[];
  final names = gemini == null
      ? const <String, FixedName>{}
      : await _askNames(
          gemini,
          [for (final t in library) p.basenameWithoutExtension(t.path)],
          ctx,
          notes,
        );
  final steps = <FileStep>[];
  final taken = <String>{for (final t in library) pathKey(t.path)};
  var same = 0, clash = 0, unread = 0;
  for (final t in library) {
    var artist = t.artist, title = t.title;
    final read = names[p.basenameWithoutExtension(t.path)];
    if (read != null) {
      // a name without an artist keeps the one already known
      if (read.artist.isNotEmpty) artist = read.artist;
      title = _fullTitle(read);
    }
    final dir = p.dirname(t.path);
    final name = artist.isEmpty || (gemini != null && read == null)
        ? null
        : libraryFileName(artist, title, p.extension(t.path), dir: dir);
    if (name == null) {
      unread++;
      continue;
    }
    if (name == p.basename(t.path)) {
      same++;
      continue;
    }
    final to = p.join(dir, name);
    final onlyCase = pathKey(to) == pathKey(t.path);
    if (!onlyCase && (File(to).existsSync() || !taken.add(pathKey(to)))) {
      clash++;
      continue;
    }
    steps.add(
      FileStep(
        from: t.path,
        to: to,
        base: t.root,
        trackId: t.id,
        artist: read != null && artist != t.artist ? artist : null,
        title: read != null && title != t.title ? title : null,
        group: p.relative(dir, from: t.root),
        size: t.size,
      ),
    );
  }
  if (same > 0) {
    notes.add('${_count(same, 'name is', 'names are')} clean already.');
  }
  if (clash > 0) {
    notes.add(
      '${_count(clash, 'file was', 'files were')} left out: another file already has that name.',
    );
  }
  if (unread > 0) {
    notes.add(
      '${_count(unread, 'file was', 'files were')} left out: artist or title is not known.',
    );
  }
  return FilePlan(FileTool.rename, steps, notes: notes);
}

/// One folder per genre inside each library folder.
Future<FilePlan> planGenreFolders(
  Catalogue cat,
  JobProgress ctx, {
  Set<int>? ids,
}) async {
  final steps = <FileStep>[];
  final taken = <String>{};
  var none = 0, there = 0, clash = 0;
  for (final t in _library(cat, ids)) {
    final genre = canonicalGenre(t.genre);
    if (genre == null) {
      none++;
      continue;
    }
    final dir = p.join(t.root, safeFolderName(genre));
    if (pathKey(p.dirname(t.path)) == pathKey(dir)) {
      there++;
      continue;
    }
    final to = p.join(dir, p.basename(t.path));
    if (File(to).existsSync() || !taken.add(pathKey(to))) {
      clash++;
      continue;
    }
    steps.add(
      FileStep(
        from: t.path,
        to: to,
        base: t.root,
        trackId: t.id,
        group: genre,
        size: t.size,
      ),
    );
  }
  steps.sort((a, b) => a.group!.compareTo(b.group!));
  return FilePlan(
    FileTool.genreFolders,
    steps,
    notes: [
      if (there > 0)
        '${_count(there, 'track is', 'tracks are')} in the right folder already.',
      if (none > 0)
        '${_count(none, 'track has', 'tracks have')} no genre and stay where they are. Run Analyse to look it up.',
      if (clash > 0)
        '${_count(clash, 'track was', 'tracks were')} left out: the genre folder already has a file with that name.',
    ],
  );
}

/// FLAC files to turn into MP3s.
Future<FilePlan> planConvert(
  Catalogue cat,
  JobProgress ctx, {
  Set<int>? ids,
  bool keep = false,
}) async {
  final flacs = [
    for (final t in _library(cat, ids))
      if (_ext(t.path) == 'flac') t,
  ];
  ctx.total = flacs.length;
  final steps = <FileStep>[];
  var have = 0;
  for (final t in flacs) {
    if (await ctx.checkpoint()) break;
    ctx
      ..message = 'Checking ${p.basename(t.path)}'
      ..tick();
    final to = p.setExtension(t.path, '.mp3');
    if (File(to).existsSync()) {
      have++;
      continue;
    }
    final cues = !readSeratoMarkers(t.path).isEmpty;
    steps.add(
      FileStep(
        from: t.path,
        to: to,
        base: t.root,
        trackId: t.id,
        group: p.relative(p.dirname(t.path), from: t.root),
        warning: cues
            ? 'Has Serato cues or loops in the file. The MP3 may not carry them.'
            : null,
        size: t.size,
        on: !cues || keep,
      ),
    );
  }
  return FilePlan(
    FileTool.convert,
    steps,
    keep: keep,
    notes: [
      if (have > 0)
        '${_count(have, 'FLAC has', 'FLACs have')} an MP3 beside it already and ${have == 1 ? 'is' : 'are'} left out.',
      'MP3 is smaller but not lossless. Until you empty the trash you can undo this.',
    ],
  );
}

/// What to plan (plain values only: it is sent to a background isolate).
class PlanRequest {
  const PlanRequest(
    this.tool, {
    this.source,
    this.root,
    this.ids,
    this.ai = false,
    this.keep = false,
  });
  final FileTool tool;

  /// The folder to import from or clean up, and the library folder to
  /// import into.
  final String? source, root;

  /// Only these tracks; null for the whole library.
  final Set<int>? ids;

  /// Let Gemini read the file names.
  final bool ai;

  /// Convert: keep the FLACs.
  final bool keep;
}

/// Makes a plan in the background; it is the job's result.
JobBody planJob(
  String dbPath,
  PlanRequest r, {
  required Secrets Function() makeSecrets,
  required GeminiCloud Function(String key) makeGemini,
}) => (ctx) async {
  final cat = Catalogue.open(dbPath);
  try {
    GeminiCloud? gemini;
    if (r.ai) {
      final key = makeSecrets().get('gemini');
      if (key == null) {
        throw FileOpException('Add your Gemini API key first (Analyse page).');
      }
      gemini = makeGemini(key);
    }
    final plan = switch (r.tool) {
      FileTool.import => await planImport(
        cat,
        r.source!,
        r.root!,
        ctx,
        gemini: gemini,
      ),
      FileTool.cleanSource => await planCleanSource(cat, r.source!, ctx),
      FileTool.duplicates => await planDuplicates(cat, ctx),
      FileTool.rename => await planRename(cat, ctx, ids: r.ids, gemini: gemini),
      FileTool.genreFolders => await planGenreFolders(cat, ctx, ids: r.ids),
      FileTool.convert => await planConvert(cat, ctx, ids: r.ids, keep: r.keep),
    };
    ctx
      ..result = plan
      ..message =
          'Ready to review: ${_count(plan.steps.length, 'file', 'files')}.';
  } finally {
    cat.close();
  }
};

// ---------------------------------------------------------------- carrying out

/// What a run did.
class FileToolResult {
  const FileToolResult(
    this.tool,
    this.done,
    this.errors,
    this.message, {
    this.batch,
  });
  final FileTool tool;
  final int done;
  final List<String> errors;
  final String message;

  /// For Undo.
  final int? batch;
}

/// Makes a 320 kbps MP3 of [from] at [to] (which must not exist), tags and
/// cover included, and checks it before it gets its final name.
Future<void> convertToMp3(
  String from,
  String to, {
  String? ffmpeg,
  ProcessRunner? run,
}) async {
  final exe = ffmpeg ?? AudioSnippetService.locateFfmpeg();
  if (exe == null) {
    throw FileOpException('ffmpeg was not found. Reinstall DJ Assistant.');
  }
  if (File(to).existsSync()) {
    throw FileOpException('“${p.basename(to)}” is already there');
  }
  final part = '$to.djassistant-part';
  try {
    final r = await (run ?? Process.run)(exe, [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-y',
      '-i',
      from,
      '-map',
      '0:a:0',
      '-map',
      '0:v?',
      '-c:v',
      'copy',
      '-c:a',
      'libmp3lame',
      '-b:a',
      '320k',
      '-map_metadata',
      '0',
      '-id3v2_version',
      '3',
      '-f',
      'mp3',
      part,
    ]);
    if (r.exitCode != 0 || !File(part).existsSync()) {
      final why = '${r.stderr}'.trim().split('\n').last;
      throw FileOpException(
        'could not be converted${why.isEmpty ? '' : ': $why'}',
      );
    }
    // the whole song must be there, not just the start of it
    final before = readMediaMeta(from).durationMs;
    final after = readMediaMeta(part).durationMs;
    if (after == null ||
        after == 0 ||
        (before != null && (before - after).abs() > 2000)) {
      throw FileOpException('the MP3 did not check out, so the FLAC was kept');
    }
    if (File(to).existsSync()) {
      throw FileOpException('“${p.basename(to)}” is already there');
    }
    File(part).renameSync(to);
  } finally {
    final f = File(part);
    if (f.existsSync()) f.deleteSync();
  }
}

/// Refuses while Serato DJ is open: it would lose track of moved files.
void _seratoClosed(List<String> seratoDirs) {
  if (seratoDirs.isNotEmpty && SeratoLibrary.isRunning()) {
    throw FileOpException(
      'Close Serato DJ first, so its crates can follow the files.',
    );
  }
}

/// Carries out the ticked steps of [plan].
Future<FileToolResult> runPlan(
  Catalogue cat,
  FilePlan plan,
  JobProgress ctx, {
  required String dataDir,
  List<String> seratoDirs = const [],
  String? ffmpeg,
  ProcessRunner? run,
}) async {
  final steps = plan.chosen.toList();
  if (steps.isEmpty) throw FileOpException('Tick at least one file.');
  if (plan.tool.movesFiles) _seratoClosed(seratoDirs);
  final ops = FileOps(cat);
  final batch = ops.begin(plan.tool.id, plan.tool.title);
  final errors = <String>[];
  var done = 0;
  ctx.total = steps.length;
  for (final s in steps) {
    if (await ctx.checkpoint()) break;
    ctx.message = '${plan.tool.title}: ${p.basename(s.from)}';
    try {
      switch (plan.tool) {
        case FileTool.import:
          ops.copy(batch, s.from, s.to!);
        case FileTool.cleanSource || FileTool.duplicates:
          if (!File(s.keeper!).existsSync()) {
            throw FileOpException('the copy to keep is no longer there');
          }
          ops.trash(
            batch,
            s.from,
            s.base,
            trackId: s.trackId,
            keeper: s.keeper,
            keeperId: s.keeperId,
          );
        case FileTool.rename || FileTool.genreFolders:
          ops.move(batch, s.from, s.to!, trackId: s.trackId);
          ops.tagged(batch, s.trackId!, _retag(cat, s));
        case FileTool.convert:
          await convertToMp3(s.from, s.to!, ffmpeg: ffmpeg, run: run);
          ops.created(batch, s.from, s.to!);
          if (!plan.keep) {
            ops.trash(
              batch,
              s.from,
              s.base,
              trackId: s.trackId,
              keeper: s.to,
              follow: true,
            );
          }
      }
      done++;
      ctx.tick();
    } on Object catch (e) {
      errors.add(
        '${p.basename(s.from)}: ${e is FileSystemException ? e.message : e}',
      );
      ctx.tick(ok: false);
    }
  }
  final (crates, _, wait) = flushSeratoRelinks(
    cat,
    seratoDirs,
    backupsDir: p.join(dataDir, 'serato_backups'),
  );
  final verb = switch (plan.tool) {
    FileTool.import => 'Imported',
    FileTool.cleanSource || FileTool.duplicates => 'Moved to the trash:',
    FileTool.rename => 'Renamed',
    FileTool.genreFolders => 'Moved',
    FileTool.convert => 'Converted',
  };
  return FileToolResult(
    plan.tool,
    done,
    errors,
    [
      '$verb ${_count(done, 'file', 'files')}.',
      if (crates > 0)
        '${_count(crates, 'Serato crate', 'Serato crates')} updated.',
      if (wait != null) 'Serato is not updated yet: $wait',
      if (errors.isNotEmpty)
        '${_count(errors.length, 'file', 'files')} could not be done.',
    ].join(' '),
    batch: done > 0 ? batch : null,
  );
}

/// Sets the artist and title that came with a new name. Returns the changes
/// made (suggestion ids), for undo.
List<int> _retag(Catalogue cat, FileStep s) {
  final ids = <int>[];
  final now = cat.db.select(
    'SELECT COALESCE(u.artist, t.artist) AS artist, COALESCE(u.title, t.title) AS title '
    'FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
    [s.trackId],
  ).firstOrNull;
  for (final (field, value) in [('artist', s.artist), ('title', s.title)]) {
    if (value == null) continue;
    insertSuggestion(
      cat,
      s.trackId!,
      field,
      now?[field] as String?,
      value,
      'File name',
      'Read from the file name in Batch rename.',
      1,
      exact: true,
    );
    final row = cat.db.select(
      "SELECT id FROM suggestions WHERE track_id=? AND field=? AND suggested_value=? AND source='File name' AND status='pending'",
      [s.trackId, field, value],
    ).firstOrNull;
    if (row == null) continue;
    SuggestionsService(cat).accept(row['id'] as int);
    ids.add(row['id'] as int);
  }
  return ids;
}

/// [runPlan] as a background job.
JobBody fileToolJob(
  String dbPath,
  String dataDir,
  FilePlan plan, {
  List<String> seratoDirs = const [],
}) => (ctx) async {
  final cat = Catalogue.open(dbPath);
  try {
    final r = await runPlan(
      cat,
      plan,
      ctx,
      dataDir: dataDir,
      seratoDirs: seratoDirs,
    );
    ctx
      ..result = r
      ..message = r.message;
  } finally {
    cat.close();
  }
};

/// Undoes a run in the background, Serato included.
JobBody undoFilesJob(
  String dbPath,
  String dataDir,
  int batch, {
  List<String> seratoDirs = const [],
}) => (ctx) async {
  final cat = Catalogue.open(dbPath);
  try {
    final ops = FileOps(cat);
    final b = ops.batches().where((x) => x.id == batch).firstOrNull;
    if (b?.tool != FileTool.import.id) _seratoClosed(seratoDirs);
    final (n, errors) = ops.undo(batch);
    final (_, _, wait) = flushSeratoRelinks(
      cat,
      seratoDirs,
      backupsDir: p.join(dataDir, 'serato_backups'),
    );
    ctx
      ..result = errors
      ..message = [
        'Undone: ${_count(n, 'step', 'steps')}.',
        if (errors.isNotEmpty)
          '${errors.length} could not be undone (${errors.first}).',
        if (wait != null) 'Serato is not updated yet: $wait',
      ].join(' ');
  } finally {
    cat.close();
  }
};

/// Updates Serato after files moved while it was open.
JobBody relinkJob(String dbPath, List<String> seratoDirs, String backupsDir) =>
    (ctx) async {
      final cat = Catalogue.open(dbPath);
      try {
        final (crates, tracks, wait) = flushSeratoRelinks(
          cat,
          seratoDirs,
          backupsDir: backupsDir,
        );
        ctx.message = wait ?? 'Updated $crates crate(s), $tracks track(s).';
      } finally {
        cat.close();
      }
    };

/// Deletes trashed files for good, in the background.
JobBody emptyTrashJob(String dbPath, [int? batch]) => (ctx) async {
  final cat = Catalogue.open(dbPath);
  try {
    final (ok, failed) = FileOps(cat).emptyTrash(batch);
    ctx.message =
        'Deleted ${_count(ok, 'file', 'files')} for good.'
        '${failed > 0 ? ' $failed could not be deleted (in use?).' : ''}';
  } finally {
    cat.close();
  }
};
