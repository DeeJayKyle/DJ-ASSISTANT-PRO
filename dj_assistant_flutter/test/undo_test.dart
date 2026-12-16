import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/crates.dart';
import 'package:dj_assistant/core/library.dart';
import 'package:dj_assistant/core/library_edit.dart';
import 'package:dj_assistant/core/removal.dart';
import 'package:dj_assistant/core/settings.dart';
import 'package:dj_assistant/core/undo.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:flutter_test/flutter_test.dart';

import 'library_test.dart' show addTrack;

void main() {
  late Catalogue c;
  late LibraryService lib;
  late CratesService crates;
  late int a, b;
  setUp(() {
    c = Catalogue.inMemory();
    lib = LibraryService(c);
    crates = CratesService(c);
    a = addTrack(c, 'a.mp3', title: 'Essence', genre: 'Afrobeats', bpm: 104);
    b = addTrack(c, 'b.mp3', title: 'Halo', genre: 'Pop', bpm: 80);
  });
  tearDown(() => c.close());

  test('undo of a removal brings back the song, its crate and its rating', () {
    final crate = crates.create(const CrateInput(name: 'Set', kind: 'manual'));
    crates.addTracks(crate.id, [a, b]);
    lib.updateUserFields([a], {'rating': 4, 'energy': 7});
    lib.setTags([a], add: ['Wedding']);
    final snap = RemovalSnapshot.take(c, [a]);
    RemovalService(c).removeFromLibrary([a]);
    expect(lib.row(a), isNull);
    expect(crates.get(crate.id).trackCount, 1);
    snap.restore();
    final r = lib.row(a)!;
    expect(r.title, 'Essence');
    expect(r.rating, 4);
    expect(r.energy, 7);
    expect(crates.get(crate.id).trackCount, 2);
    expect(lib.listTags(), [('Wedding', 1)]);
    expect(RemovalService(c).hidden(), isEmpty, reason: 'no longer skipped');
  });

  test('undo of energy, tags and crate removals puts back what was there', () {
    lib.updateUserFields([a], {'energy': 3});
    final e = EnergySnapshot.take(lib, [a, b]);
    lib.updateUserFields([a, b], {'energy': 9});
    e.restore();
    expect(lib.row(a)!.energy, 3);
    expect(lib.row(b)!.energy, isNull);

    lib.setTags([a], add: ['Peak']);
    final t = TagSnapshot.take(lib, [a, b], 'Peak');
    lib.setTags([a, b], add: ['Peak']);
    t.restore();
    expect(lib.listTags(), [('Peak', 1)], reason: 'a had it before');

    final smart = crates.create(
      const CrateInput(
        name: 'Afro',
        kind: 'smart',
        rules: {
          'match': 'all',
          'rules': [
            {
              'kind': 'condition',
              'field': 'genre',
              'op': 'equals',
              'value': 'Afrobeats',
            },
          ],
        },
      ),
    );
    final cr = CrateRowsSnapshot.take(c, smart.id, [a]);
    crates.removeTracks(smart.id, [a]);
    expect(crates.get(smart.id).trackCount, 0);
    cr.restore();
    expect(crates.get(smart.id).trackCount, 1);
  });

  test('backups before tag writes are on unless turned off', () {
    expect(SettingsService(c, MemorySecrets()).all()['write_backups'], isTrue);
    SettingsService(c, MemorySecrets()).set('write_backups', false);
    expect(SettingsService(c, MemorySecrets()).all()['write_backups'], isFalse);
  });
}
