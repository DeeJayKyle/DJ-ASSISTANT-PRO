import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'catalogue.dart';
import 'paths.dart';
import 'serato_backup.dart';
import 'serato_library.dart';
import 'suggestions.dart';

/// Every tool that copies, moves, renames or trashes music files goes
/// through here, so all of them keep the same promises:
///
/// * Nothing is ever overwritten, and nothing is deleted: a removed file goes
///   to a trash folder on the same drive, which only the DJ empties.
/// * Each step is written down before it happens, so every run can be undone
///   later, also after a restart or a crash.
/// * The track keeps its crates, ratings, cues and analysis when its file
///   moves, and Serato's crates and library follow it.
const trashFolder = '_DJ Assistant Trash';

class FileOpException implements Exception {
  FileOpException(this.message);
  final String message;
  @override
  String toString() => message;
}

Never _no(String m) => throw FileOpException(m);

/// One run of a tool, as History lists it.
class ToolBatch {
  ToolBatch(Map<String, Object?> r)
    : id = r['id'] as int,
      tool = r['tool'] as String,
      title = r['title'] as String,
      at = r['at'] as int,
      undoneAt = r['undone_at'] as int?,
      done = r['done'] as int,
      failed = r['failed'] as int,
      trashed = r['trashed'] as int,
      purged = r['purged'] as int;
  final int id;
  final String tool, title;
  final int at;
  final int? undoneAt;

  /// Steps in place, steps that failed, files now in the trash, and files
  /// deleted for good.
  final int done, failed, trashed, purged;

  bool get canUndo => undoneAt == null && done > 0;
}

class FileOps {
  FileOps(this.cat);
  final Catalogue cat;

  int begin(String tool, String title) {
    cat.db.execute('INSERT INTO tool_batches(tool, title, at) VALUES (?,?,?)', [
      tool,
      title,
      nowMs(),
    ]);
    return cat.db.lastInsertRowId;
  }

  /// Every run, newest first.
  List<ToolBatch> batches() => [
    for (final r in cat.db.select(
      'SELECT b.id, b.tool, b.title, b.at, b.undone_at, '
      "COALESCE(SUM(o.status='done'),0) AS done, "
      "COALESCE(SUM(o.status='failed'),0) AS failed, "
      "COALESCE(SUM(o.op='trash' AND o.status='done'),0) AS trashed, "
      "COALESCE(SUM(o.status='purged'),0) AS purged "
      'FROM tool_batches b LEFT JOIN tool_ops o ON o.batch_id=b.id '
      'GROUP BY b.id HAVING COUNT(o.id)>0 ORDER BY b.id DESC',
    ))
      ToolBatch(Map.of(r)),
  ];

  int _log(
    int batch,
    String op,
    String from,
    String to, {
    int? trackId,
    Map<String, Object?> detail = const {},
  }) {
    cat.db.execute(
      'INSERT INTO tool_ops(batch_id, op, track_id, from_path, to_path, status, detail_json, at) '
      "VALUES (?,?,?,?,?,'pending',?,?)",
      [batch, op, trackId, from, to, jsonEncode(detail), nowMs()],
    );
    return cat.db.lastInsertRowId;
  }

  void _status(int op, String status, [String? error]) => cat.db.execute(
    'UPDATE tool_ops SET status=?, error=? WHERE id=?',
    [status, error, op],
  );

  T _tx<T>(T Function() f) {
    cat.db.execute('SAVEPOINT file_op');
    try {
      final r = f();
      cat.db.execute('RELEASE file_op');
      return r;
    } catch (_) {
      cat.db.execute('ROLLBACK TO file_op');
      cat.db.execute('RELEASE file_op');
      rethrow;
    }
  }

  /// Runs [act] on the disk and then [after] in the catalogue as step [op].
  void _step(int op, void Function() act, void Function() after) {
    try {
      act();
    } on Object catch (e) {
      final m = _reason(e);
      _status(op, 'failed', m);
      _no(m);
    }
    _tx(() {
      after();
      _status(op, 'done');
    });
  }

  static String _reason(Object e) => switch (e) {
    FileOpException() => e.message,
    FileSystemException() =>
      e.osError?.errorCode == 32
          ? 'the file is open in another app'
          : e.osError?.message ?? e.message,
    _ => '$e',
  };

  /// The entry (if any) that would stop a track from taking [path].
  void _freeInCatalogue(String path, int? trackId) {
    final r = cat.db.select('SELECT id FROM tracks WHERE path_key=?', [
      pathKey(path),
    ]).firstOrNull;
    if (r != null && r['id'] != trackId) {
      _no('another track in your library is listed under that name');
    }
  }

  /// Points track [id] at [path] (in its own library folder).
  void _pointTrack(int id, String path) {
    final root = cat.db.select(
      'SELECT r.path FROM tracks t JOIN library_roots r ON r.id=t.root_id WHERE t.id=?',
      [id],
    ).firstOrNull?['path'];
    cat.db.execute(
      'UPDATE tracks SET path=?, path_key=?, rel_path=?, file_name=?, extension=? WHERE id=?',
      [
        path,
        pathKey(path),
        root is String && p.isWithin(root, path)
            ? p.relative(path, from: root)
            : p.basename(path),
        p.basename(path),
        p.extension(path).replaceFirst('.', '').toLowerCase(),
        id,
      ],
    );
  }

  /// Rolling a tag write back later must find the file under its new name.
  void _pointHistory(String from, String to) =>
      cat.db.execute('UPDATE change_log SET path=? WHERE path=?', [to, from]);

  static bool _exists(String path) =>
      FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

  /// Renames [from] to [to] on the same drive. Never overwrites; a change
  /// of capitals alone goes through a temporary name.
  static void _move(String from, String to) {
    if (!File(from).existsSync()) _no('the file is no longer there');
    if (from == to) return;
    Directory(p.dirname(to)).createSync(recursive: true);
    final sameFile = _exists(to) && FileSystemEntity.identicalSync(from, to);
    if (_exists(to) && !sameFile) {
      _no('a file named “${p.basename(to)}” is already there');
    }
    if (sameFile) {
      final tmp = '$from.djassistant-tmp';
      File(from).renameSync(tmp);
      try {
        File(tmp).renameSync(to);
      } catch (_) {
        File(tmp).renameSync(from);
        rethrow;
      }
    } else {
      File(from).renameSync(to);
    }
  }

  static void _copy(String from, String to) {
    if (_exists(to)) _no('a file named “${p.basename(to)}” is already there');
    Directory(p.dirname(to)).createSync(recursive: true);
    final part = '$to.djassistant-part';
    try {
      final size = File(from).lengthSync();
      File(from).copySync(part);
      if (File(part).lengthSync() != size) _no('the copy was incomplete');
      if (_exists(to)) _no('a file named “${p.basename(to)}” is already there');
      File(part).renameSync(to);
    } finally {
      final f = File(part);
      if (f.existsSync()) f.deleteSync();
    }
  }

  /// Copies [from] (left untouched) to [to].
  void copy(int batch, String from, String to) =>
      _step(_log(batch, 'copy', from, to), () => _copy(from, to), () {});

  /// Notes a file another program made ([to], made from [from]).
  void created(int batch, String from, String to) =>
      _status(_log(batch, 'create', from, to), 'done');

  /// Moves or renames [from] to [to]; its track and Serato follow.
  void move(int batch, String from, String to, {int? trackId}) {
    final op = _log(batch, 'move', from, to, trackId: trackId);
    _step(
      op,
      () {
        if (trackId != null) _freeInCatalogue(to, trackId);
        _move(from, to);
      },
      () {
        if (trackId != null) _pointTrack(trackId, to);
        _pointHistory(from, to);
        _relink(op, 'move', from, to);
      },
    );
    _tidy(p.dirname(from));
  }

  /// Puts [from] into the trash of [base] (its library or source folder).
  ///
  /// With [keeper] (another copy that stays), crates holding the trashed
  /// track get the keeper instead, here and in Serato. With [follow] the
  /// track itself carries on as the keeper file (an MP3 made from a FLAC).
  void trash(
    int batch,
    String from,
    String base, {
    int? trackId,
    String? keeper,
    int? keeperId,
    bool follow = false,
  }) {
    final op = _log(batch, 'trash', from, '', trackId: trackId);
    final rel = p.isWithin(base, from)
        ? p.relative(from, from: base)
        : p.basename(from);
    final to = p.join(base, trashFolder, '$batch-$op', rel);
    cat.db.execute('UPDATE tool_ops SET to_path=? WHERE id=?', [to, op]);
    final detail = <String, Object?>{if (follow) 'follow': keeper};
    void save() => cat.db.execute(
      'UPDATE tool_ops SET detail_json=? WHERE id=?',
      [jsonEncode(detail), op],
    );
    save();
    _step(op, () {
      if (follow && trackId != null) _freeInCatalogue(keeper!, trackId);
      _move(from, to);
    }, () => _trashed(op, from, to, trackId, detail, keeper, keeperId, save));
    _tidy(p.dirname(from));
  }

  void _trashed(
    int op,
    String from,
    String to,
    int? trackId,
    Map<String, Object?> detail,
    String? keeper,
    int? keeperId,
    void Function() save,
  ) {
    if (detail['follow'] is String) {
      if (trackId != null) _pointTrack(trackId, keeper!);
      _relink(op, 'move', from, keeper!);
      return;
    }
    if (trackId != null) {
      _pointTrack(trackId, to);
      _pointHistory(from, to);
      cat.db.execute(
        "UPDATE tracks SET presence='missing', removed_at=? WHERE id=?",
        [nowMs(), trackId],
      );
      if (keeperId != null) {
        detail['crates'] = _swapInCrates(trackId, keeperId);
        detail['keeper_id'] = keeperId;
        save();
      }
    }
    if (keeper != null) _relink(op, 'replace', from, keeper);
  }

  /// Puts [keep] where [gone] was in the app's own crates. Returns what is
  /// needed to undo it.
  List<Map<String, Object?>> _swapInCrates(int gone, int keep) {
    final out = <Map<String, Object?>>[];
    for (final r in cat.db.select(
      'SELECT crate_id, mode, position, added_at FROM crate_tracks WHERE track_id=?',
      [gone],
    )) {
      final had = cat.db.select(
        'SELECT 1 FROM crate_tracks WHERE crate_id=? AND track_id=?',
        [r['crate_id'], keep],
      ).isNotEmpty;
      if (!had) {
        cat.db.execute(
          'INSERT INTO crate_tracks(crate_id, track_id, mode, position, added_at) VALUES (?,?,?,?,?)',
          [r['crate_id'], keep, r['mode'], r['position'], r['added_at']],
        );
      }
      cat.db.execute(
        'DELETE FROM crate_tracks WHERE crate_id=? AND track_id=?',
        [r['crate_id'], gone],
      );
      out.add({...r, 'had': had});
    }
    return out;
  }

  /// Notes changes to tags made with a rename (suggestion ids), so undo
  /// takes them back too.
  void tagged(int batch, int trackId, List<int> suggestionIds) {
    if (suggestionIds.isEmpty) return;
    _status(
      _log(
        batch,
        'tags',
        '',
        '',
        trackId: trackId,
        detail: {'suggestions': suggestionIds},
      ),
      'done',
    );
  }

  /// Removes [dir] and its parents while they are empty, stopping at a
  /// library folder. Never touches a folder that holds anything.
  void _tidy(String dir) {
    final roots = {
      for (final r in cat.db.select('SELECT path_key FROM library_roots'))
        r['path_key'] as String,
    };
    var d = dir;
    while (roots.any((r) => keyIsWithin(pathKey(d), r) && pathKey(d) != r) ||
        p.split(d).contains(trashFolder)) {
      try {
        if (Directory(d).listSync().isNotEmpty) return;
        Directory(d).deleteSync();
      } on FileSystemException {
        return;
      }
      d = p.dirname(d);
    }
  }

  // ------------------------------------------------------------------ undo

  /// Undoes run [batch], last step first. Files the run made (imported
  /// copies, converted MP3s) go to the trash, not away. Returns (steps
  /// undone, what could not be).
  (int, List<String>) undo(int batch) {
    final b = batches().where((x) => x.id == batch).firstOrNull;
    if (b == null || b.undoneAt != null) _no('this was already undone');
    var ok = 0;
    int? removals;
    final errors = <String>[];
    for (final r in cat.db.select(
      "SELECT * FROM tool_ops WHERE batch_id=? AND status='done' ORDER BY id DESC",
      [batch],
    )) {
      final id = r['id'] as int, op = r['op'] as String;
      final from = r['from_path'] as String, to = r['to_path'] as String;
      final trackId = r['track_id'] as int?;
      final detail = jsonDecode(
        r['detail_json'] as String? ?? '{}',
      ) as Map<String, Object?>;
      try {
        switch (op) {
          case 'copy' || 'create':
            if (File(to).existsSync()) {
              // never put the last copy of a song in the trash
              if (!File(from).existsSync()) {
                _no('the original is gone, so this copy stays');
              }
              removals ??= begin('undo', 'Undone: ${b.title}');
              final t = cat.db.select(
                "SELECT id FROM tracks WHERE path_key=? AND presence='present'",
                [pathKey(to)],
              ).firstOrNull;
              trash(removals, to, _baseOf(to), trackId: t?['id'] as int?);
            }
            _status(id, 'undone');
          case 'move':
            _unmove(id, from, to, trackId);
          case 'trash':
            _untrash(id, from, to, trackId, detail);
          case 'tags':
            SuggestionsService(cat).undoMany(
              ((detail['suggestions'] as List?) ?? const []).cast<int>(),
            );
            _status(id, 'undone');
        }
        ok++;
      } on Object catch (e) {
        errors.add('${p.basename(from.isEmpty ? to : from)}: ${_reason(e)}');
      }
    }
    if (errors.isEmpty) {
      cat.db.execute('UPDATE tool_batches SET undone_at=? WHERE id=?', [
        nowMs(),
        batch,
      ]);
    }
    return (ok, errors);
  }

  /// The library folder [path] is in, else its own folder.
  String _baseOf(String path) {
    for (final r in cat.db.select('SELECT path FROM library_roots')) {
      final root = r['path'] as String;
      if (keyIsWithin(pathKey(path), pathKey(root))) return root;
    }
    return p.dirname(path);
  }

  void _unmove(int op, String from, String to, int? trackId) {
    if (trackId != null) _freeInCatalogue(from, trackId);
    _move(to, from);
    _tx(() {
      if (trackId != null) _pointTrack(trackId, from);
      _pointHistory(to, from);
      _unlink(op, 'move', to, from);
      _status(op, 'undone');
    });
    _tidy(p.dirname(to));
  }

  void _untrash(
    int op,
    String from,
    String to,
    int? trackId,
    Map<String, Object?> detail,
  ) {
    if (trackId != null) _freeInCatalogue(from, trackId);
    _move(to, from);
    _tx(() {
      if (trackId != null) {
        _pointTrack(trackId, from);
        _pointHistory(to, from);
        cat.db.execute(
          "UPDATE tracks SET presence='present', removed_at=NULL WHERE id=?",
          [trackId],
        );
        final keep = detail['keeper_id'];
        for (final c in (detail['crates'] as List? ?? const [])) {
          if (c is! Map) continue;
          cat.db.execute(
            'INSERT OR IGNORE INTO crate_tracks(crate_id, track_id, mode, position, added_at) '
            'SELECT id, ?, ?, ?, ? FROM crates WHERE id=?',
            [trackId, c['mode'], c['position'], c['added_at'], c['crate_id']],
          );
          if (c['had'] != true) {
            cat.db.execute(
              'DELETE FROM crate_tracks WHERE crate_id=? AND track_id=?',
              [c['crate_id'], keep],
            );
          }
        }
      }
      final follow = detail['follow'];
      _unlink(op, 'move', follow is String ? follow : to, from);
      _status(op, 'undone');
    });
    _tidy(p.dirname(to));
  }

  /// Finishes the bookkeeping of a step that a crash or power cut
  /// interrupted. Call before anything else uses the catalogue.
  void recover() {
    for (final r in cat.db.select(
      "SELECT * FROM tool_ops WHERE status='pending' ORDER BY id",
    )) {
      final id = r['id'] as int;
      final from = r['from_path'] as String, to = r['to_path'] as String;
      final trackId = r['track_id'] as int?;
      final moved = to.isNotEmpty && _exists(to) && !_exists(from);
      try {
        switch (r['op']) {
          case 'move' when moved:
            _tx(() {
              if (trackId != null) _pointTrack(trackId, to);
              _pointHistory(from, to);
              _relink(id, 'move', from, to);
              _status(id, 'done');
            });
          case 'trash' when moved:
            final detail = jsonDecode(
              r['detail_json'] as String? ?? '{}',
            ) as Map<String, Object?>;
            _tx(() {
              _trashed(
                id,
                from,
                to,
                trackId,
                detail,
                detail['follow'] as String?,
                null,
                () {},
              );
              _status(id, 'done');
            });
          case 'copy' when _exists(to):
            _status(id, 'done');
          default:
            _status(id, 'failed', 'interrupted');
        }
      } on Object catch (e) {
        _status(id, 'failed', _reason(e));
      }
    }
  }

  // ----------------------------------------------------------------- trash

  /// Files in the trash: (count, bytes).
  (int, int) trashSize() {
    var n = 0, bytes = 0;
    for (final r in _trashRows(null)) {
      final f = File(r['to_path'] as String);
      if (!f.existsSync()) continue;
      n++;
      bytes += f.lengthSync();
    }
    return (n, bytes);
  }

  List<Map<String, Object?>> _trashRows(int? batch) => cat.db.select(
    "SELECT id, to_path, track_id FROM tool_ops WHERE op='trash' AND status='done'"
    '${batch == null ? '' : ' AND batch_id=$batch'}',
  );

  /// Deletes the trashed files of [batch] (or all of them) for good. Only
  /// files this app put there; anything else in the folder stays. Returns
  /// (deleted, failed).
  (int, int) emptyTrash([int? batch]) {
    var ok = 0, failed = 0;
    for (final r in _trashRows(batch)) {
      final path = r['to_path'] as String;
      if (!p.split(path).contains(trashFolder)) continue;
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
        _tidy(p.dirname(path));
        _tx(() {
          _status(r['id'] as int, 'purged');
          cat.db.execute(
            "DELETE FROM tracks WHERE id=? AND presence='missing' AND path_key=?",
            [r['track_id'], pathKey(path)],
          );
        });
        ok++;
      } on FileSystemException {
        failed++;
      }
    }
    return (ok, failed);
  }

  // ---------------------------------------------------------------- Serato

  void _relink(int op, String kind, String from, String to) => cat.db.execute(
    'INSERT INTO serato_relinks(op_id, kind, from_path, to_path) VALUES (?,?,?,?)',
    [op, kind, from, to],
  );

  /// Takes back step [op]'s Serato change: dropped when Serato has not been
  /// updated yet, otherwise queued the other way round.
  void _unlink(int op, String kind, String from, String to) {
    for (final r in cat.db.select(
      'SELECT id, kind, done_at, detail_json, from_path, to_path FROM serato_relinks WHERE op_id=?',
      [op],
    )) {
      if (r['done_at'] == null) {
        cat.db.execute('DELETE FROM serato_relinks WHERE id=?', [r['id']]);
      } else if (r['kind'] == 'replace') {
        cat.db.execute(
          'INSERT INTO serato_relinks(op_id, kind, from_path, to_path, detail_json) '
          "VALUES (?,'restore',?,?,?)",
          [op, r['to_path'], r['from_path'], r['detail_json']],
        );
      } else if (r['kind'] == 'move') {
        _relink(op, 'move', from, to);
      }
    }
  }
}

/// Serato changes waiting for Serato DJ to close.
int seratoRelinksQueued(Catalogue cat) =>
    cat.db
            .select(
              'SELECT COUNT(*) AS n FROM serato_relinks WHERE done_at IS NULL',
            )
            .first['n']
        as int;

/// Makes Serato's crates and library follow files that moved, in every
/// `_Serato_` folder. Backed up first; refused (and kept for later) while
/// Serato DJ is open. Returns (crates changed, library tracks changed, a
/// note when it has to wait).
(int, int, String?) flushSeratoRelinks(
  Catalogue cat,
  List<String> seratoDirs, {
  String? backupsDir,
}) {
  final rows = cat.db.select(
    'SELECT id, kind, from_path, to_path, detail_json FROM serato_relinks '
    'WHERE done_at IS NULL ORDER BY id',
  );
  if (rows.isEmpty || seratoDirs.isEmpty) return (0, 0, null);
  final backups = backupsDir == null ? null : SeratoBackups(backupsDir);
  final links = [
    for (final r in rows)
      SeratoRelink(
        r['kind'] as String,
        r['from_path'] as String,
        r['to_path'] as String,
        r['detail_json'] as String?,
      ),
  ];
  var crates = 0, tracks = 0;
  for (final d in seratoDirs) {
    try {
      final (c, t) = SeratoLibrary(d, backups: backups).relink(links);
      crates += c;
      tracks += t;
    } on SeratoLibraryException catch (e) {
      return (crates, tracks, e.message);
    } on FileSystemException catch (e) {
      return (
        crates,
        tracks,
        "Serato's files could not be changed: ${e.message}",
      );
    }
  }
  final now = nowMs();
  for (final (i, r) in rows.indexed) {
    cat.db.execute(
      'UPDATE serato_relinks SET done_at=?, detail_json=? WHERE id=?',
      [now, links[i].detailJson, r['id']],
    );
  }
  return (crates, tracks, null);
}
