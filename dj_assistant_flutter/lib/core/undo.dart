import 'catalogue.dart';
import 'library.dart';
import 'library_edit.dart';
import 'text.dart';

/// Snapshots taken just before a one-click change to the selection (remove
/// from the library, remove from a crate, set energy, add a tag), so the
/// "Undo" button on its message can put back exactly what was there.
///
/// Each snapshot only lives as long as that message; it is not a history.
abstract class UndoSnapshot {
  /// Puts back what the snapshot saw.
  void restore();
}

/// Removing songs from the library deletes the track rows, which cascades to
/// their crates, ratings, tags and analysis (and clears links to them in
/// other tables). This keeps every one of those rows, found through the
/// schema's foreign keys, so tables added later are covered too.
class RemovalSnapshot implements UndoSnapshot {
  RemovalSnapshot._(this.cat, this._tracks, this._rows, this._links);
  final Catalogue cat;
  final List<Map<String, Object?>> _tracks;

  /// Rows deleted with the tracks: table → rows.
  final Map<String, List<Map<String, Object?>>> _rows;

  /// Links set to NULL with the tracks: (table, column, rowid, track id).
  final List<(String, String, int, int)> _links;

  factory RemovalSnapshot.take(Catalogue cat, List<int> ids) {
    final db = cat.db;
    final marks = List.filled(ids.length, '?').join(',');
    final tracks = [
      for (final r in db.select(
        'SELECT * FROM tracks WHERE id IN ($marks)',
        ids,
      ))
        Map<String, Object?>.of(r),
    ];
    final rows = <String, List<Map<String, Object?>>>{};
    final links = <(String, String, int, int)>[];
    for (final t in db.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
    )) {
      final table = t['name'] as String;
      for (final fk in db.select('SELECT * FROM pragma_foreign_key_list(?)', [
        table,
      ])) {
        if (fk['table'] != 'tracks') continue;
        final col = fk['from'] as String;
        if ('${fk['on_delete']}'.toUpperCase() == 'CASCADE') {
          (rows[table] ??= []).addAll([
            for (final r in db.select(
              'SELECT * FROM "$table" WHERE "$col" IN ($marks)',
              ids,
            ))
              Map<String, Object?>.of(r),
          ]);
        } else {
          for (final r in db.select(
            'SELECT rowid AS rid, "$col" AS tid FROM "$table" WHERE "$col" IN ($marks)',
            ids,
          )) {
            links.add((table, col, r['rid'] as int, r['tid'] as int));
          }
        }
      }
    }
    return RemovalSnapshot._(cat, tracks, rows, links);
  }

  void _insert(String table, Map<String, Object?> row) {
    final cols = row.keys.map((c) => '"$c"').join(',');
    final marks = List.filled(row.length, '?').join(',');
    cat.db.execute(
      'INSERT OR REPLACE INTO "$table"($cols) VALUES ($marks)',
      row.values.toList(),
    );
  }

  @override
  void restore() {
    final db = cat.db;
    db.execute('BEGIN');
    try {
      for (final t in _tracks) {
        _insert('tracks', t);
        db.execute('DELETE FROM hidden_tracks WHERE path_key=?', [
          t['path_key'],
        ]);
      }
      for (final e in _rows.entries) {
        for (final r in e.value) {
          _insert(e.key, r);
        }
      }
      for (final (table, col, rid, tid) in _links) {
        db.execute('UPDATE "$table" SET "$col"=? WHERE rowid=?', [tid, rid]);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}

/// A crate's own rows for some tracks (included, excluded, their position).
class CrateRowsSnapshot implements UndoSnapshot {
  CrateRowsSnapshot.take(this.cat, this.crateId, this.ids)
    : _rows = [
        for (final r in cat.db.select(
          'SELECT * FROM crate_tracks WHERE crate_id=? AND track_id IN '
          '(${List.filled(ids.length, '?').join(',')})',
          [crateId, ...ids],
        ))
          Map<String, Object?>.of(r),
      ];
  final Catalogue cat;
  final int crateId;
  final List<int> ids;
  final List<Map<String, Object?>> _rows;

  @override
  void restore() {
    final db = cat.db;
    db.execute('BEGIN');
    try {
      for (final id in ids) {
        db.execute('DELETE FROM crate_tracks WHERE crate_id=? AND track_id=?', [
          crateId,
          id,
        ]);
      }
      for (final r in _rows) {
        db.execute(
          'INSERT INTO crate_tracks(${r.keys.join(',')}) VALUES '
          '(${List.filled(r.length, '?').join(',')})',
          r.values.toList(),
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}

/// The DJ's own energy on some tracks (null where they had none).
class EnergySnapshot implements UndoSnapshot {
  EnergySnapshot.take(this.lib, List<int> ids)
    : _before = {
        for (final id in ids)
          id:
              lib.cat.db.select(
                    'SELECT energy FROM track_user WHERE track_id=?',
                    [id],
                  ).firstOrNull?['energy']
                  as int?,
      };
  final LibraryService lib;
  final Map<int, int?> _before;

  @override
  void restore() {
    final byValue = <int?, List<int>>{};
    for (final e in _before.entries) {
      (byValue[e.value] ??= []).add(e.key);
    }
    for (final e in byValue.entries) {
      lib.updateUserFields(e.value, {'energy': e.key});
    }
  }
}

/// Which tracks did not have [tag] yet, so Undo takes it off only those.
class TagSnapshot implements UndoSnapshot {
  TagSnapshot.take(this.lib, List<int> ids, this.tag)
    : _new = [
        for (final id in ids)
          if (lib.cat.db.select(
            'SELECT 1 FROM track_tags tt JOIN tags g ON g.id=tt.tag_id '
            'WHERE tt.track_id=? AND g.name_fold=?',
            [id, fold(tag.trim())],
          ).isEmpty)
            id,
      ];
  final LibraryService lib;
  final String tag;
  final List<int> _new;

  @override
  void restore() {
    if (_new.isNotEmpty) lib.setTags(_new, remove: [tag]);
  }
}
