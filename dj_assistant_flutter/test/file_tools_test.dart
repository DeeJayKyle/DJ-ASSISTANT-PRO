import 'dart:io';
import 'dart:typed_data';

import 'package:dj_assistant/app/session.dart';
import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/file_names.dart';
import 'package:dj_assistant/core/file_ops.dart';
import 'package:dj_assistant/core/jobs.dart';
import 'package:dj_assistant/core/library_edit.dart';
import 'package:dj_assistant/core/library.dart';
import 'package:dj_assistant/core/name_duplicates.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/core/serato_database.dart';
import 'package:dj_assistant/core/serato_guard.dart';
import 'package:dj_assistant/core/serato_library.dart';
import 'package:dj_assistant/core/tags.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/services/cloud/audio_snippet_service.dart';
import 'package:dj_assistant/services/files/file_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'cloud_test.dart' show fakeGemini, noOnline;
import 'scanner_test.dart' show copyLibrary;

List<int> _u16(String s) => [
  for (final u in s.codeUnits) ...[u >> 8, u & 0xFF],
];
List<int> _chunk(String tag, List<int> data) => [
  ...tag.codeUnits,
  for (final n in [24, 16, 8, 0]) data.length >> n & 0xFF,
  ...data,
];

void main() {
  group('names', () {
    test('safe on Windows', () {
      expect(safeFileName('AC/DC: "Live"?'), 'AC, DC Live');
      expect(safeFileName('  a\tb.. '), 'a b');
      expect(safeFolderName('CON'), '_CON');
      expect(safeFolderName('???'), '_');
      expect(
        libraryFileName('Fisher', 'Losing It (Extended Mix)', '.mp3'),
        'Fisher - Losing It (Extended Mix).mp3',
      );
      expect(libraryFileName('', 'Losing It', '.mp3'), 'Losing It.mp3');
      expect(libraryFileName('Fisher', ' ', '.mp3'), isNull);
      final long = libraryFileName('A', 'x' * 150, '.mp3', dir: 'd' * 130)!;
      expect(130 + 1 + long.length, lessThanOrEqualTo(240));
    });

    test('named remixes and parts are different songs', () {
      int groups(List<String> titles) => findNameDuplicates([
        for (final (i, t) in titles.indexed) (i, 'Fisher', t),
      ]).length;
      expect(groups(['Losing It', 'Losing it']), 1);
      expect(
        groups(['Losing It (Skrillex Remix)', 'Losing It (Chris Lake Remix)']),
        0,
      );
      expect(
        groups(['Losing It (Skrillex Remix)', 'losing it [skrillex remix]']),
        1,
      );
      expect(groups(['Losing It', 'Losing It (Extended Mix)']), 0);
      expect(
        groups([
          'A Very Long Song Name Part 1',
          'A Very Long Song Name Part 2',
        ]),
        0,
      );
    });
  });

  test('Serato library: only the path of moved tracks changes', () {
    Uint8List db(String a) => Uint8List.fromList([
      ..._chunk('vrsn', _u16('2.0')),
      ..._chunk('otrk', [
        ..._chunk('ttyp', _u16('mp3')),
        ..._chunk('pfil', _u16(a)),
        ..._chunk('bcue', [1, 2, 3, 4]),
      ]),
      ..._chunk('otrk', _chunk('pfil', _u16('Music/other.mp3'))),
    ]);
    final (out, n) = relinkSeratoDatabase(db('Music/a.mp3'), [
      ('music/A.mp3', 'Music/b.mp3'),
      ('Music/b.mp3', 'Music/House/b.mp3'),
    ]);
    expect(n, 1);
    expect(out, db('Music/House/b.mp3'));
    expect(relinkSeratoDatabase(out, [('x', 'y')]).$2, 0);
  });

  group('tools', () {
    late Directory music;
    late Catalogue cat;
    late String serato;
    late FileOps ops;
    var open = false;
    final ctx = LocalProgress();

    setUp(() async {
      open = false;
      SeratoLibrary.isRunning = () => open;
      music = copyLibrary();
      cat = Catalogue.open(p.join(music.parent.path, 'c.sqlite3'));
      RootsService(cat).add(music.path);
      await runScan(cat);
      ops = FileOps(cat);
      serato = p.join(music.parent.path, '_Serato_');
      Directory(p.join(serato, 'Subcrates')).createSync(recursive: true);
    });
    tearDown(() {
      SeratoLibrary.isRunning = seratoRunningNow;
      cat.close();
      music.parent.deleteSync(recursive: true);
    });

    Future<FileToolResult> run(FilePlan plan) => runPlan(
      cat,
      plan,
      ctx,
      dataDir: music.parent.path,
      seratoDirs: [serato],
    );
    int idOf(String name) =>
        cat.db.select('SELECT id FROM tracks WHERE file_name=?', [
              name,
            ]).first['id']
            as int;
    String pathOf(int id) =>
        cat.db.select('SELECT path FROM tracks WHERE id=?', [id]).first['path']
            as String;
    List<String> crate(String name) {
      final lib = SeratoLibrary(serato);
      return [for (final x in lib.crate(name)!.paths) lib.absolute(x)];
    }

    Map<String, int> disk() => {
      for (final f in music.listSync(recursive: true).whereType<File>())
        p.relative(f.path, from: music.path): f.lengthSync(),
    };

    test(
      'genre folders: files, library and Serato move; undo restores',
      () async {
        final id = idOf('Lagos Lights - Sunrise Groove.mp3');
        LibraryService(cat).updateUserFields([id], {'genre': 'tech house'});
        final before = disk();
        final old = pathOf(id);
        SeratoLibrary(serato).save('Set', [old]);
        final plan = await planGenreFolders(cat, ctx, ids: {id});
        expect(plan.steps.single.to, contains('Tech House'));
        final r = await run(plan);
        expect(r.errors, isEmpty);
        expect(r.done, 1);
        final now = pathOf(id);
        expect(
          p.relative(now, from: music.path),
          p.join('Tech House', 'Lagos Lights - Sunrise Groove.mp3'),
        );
        expect(File(now).existsSync(), isTrue);
        expect(crate('Set'), [now]);
        // a scan keeps it as the same track
        final s = await runScan(cat);
        expect((s.added, s.missing), (0, 0));
        final (_, errors) = ops.undo(r.batch!);
        expect(errors, isEmpty);
        flushSeratoRelinks(cat, [serato]);
        expect(pathOf(id), old);
        expect(crate('Set'), [old]);
        expect(disk(), before);
        expect(
          Directory(p.join(music.path, 'Tech House')).existsSync(),
          isFalse,
        );
        expect(ops.batches().first.canUndo, isFalse);
      },
    );

    test('nothing moves while Serato is open', () async {
      final id = idOf('Lagos Lights - Sunrise Groove.mp3');
      LibraryService(cat).updateUserFields([id], {'genre': 'House Classics'});
      final plan = await planGenreFolders(cat, ctx, ids: {id});
      open = true;
      final before = disk();
      await expectLater(run(plan), throwsA(isA<FileOpException>()));
      expect(disk(), before);
    });

    test('never overwrites, and says why', () async {
      final id = idOf('Lagos Lights - Sunrise Groove.mp3');
      LibraryService(cat).updateUserFields([id], {'genre': 'Techno'});
      final plan = await planGenreFolders(cat, ctx, ids: {id});
      File(plan.steps.single.to!)
        ..createSync(recursive: true)
        ..writeAsStringSync('mine');
      final r = await run(plan);
      expect((r.done, r.errors.length), (0, 1));
      expect(File(plan.steps.single.to!).readAsStringSync(), 'mine');
      expect(File(pathOf(id)).existsSync(), isTrue);
    });

    test(
      'duplicates: best copy stays, crates follow, undo and emptying',
      () async {
        final keepFrom = idOf('Lagos Lights - Sunrise Groove.mp3');
        final copy = idOf('Sunrise Groove (copy).mp3');
        for (final id in [keepFrom, copy]) {
          LibraryService(cat).updateUserFields(
            [id],
            {'artist': 'Dup Artist', 'title': 'Dup Song'},
          );
        }
        final plan = await planDuplicates(cat, ctx);
        final step = plan.steps.singleWhere(
          (s) => s.group == 'Dup Artist – Dup Song',
        );
        for (final s in plan.steps) {
          s.on = identical(s, step);
        }
        final gone = step.trackId!, kept = step.keeperId!;
        final gonePath = pathOf(gone), keptPath = pathOf(kept);
        SeratoLibrary(serato)
          ..save('One', [gonePath])
          ..save('Both', [gonePath, keptPath]);
        cat.db.execute(
          "INSERT INTO crates(id, name, kind, created_at, updated_at) VALUES (1,'c','manual',0,0)",
        );
        cat.db.execute(
          'INSERT INTO crate_tracks(crate_id, track_id, position, added_at) VALUES (1,?,3,0)',
          [gone],
        );
        List<Object?> inCrate() => [
          for (final r in cat.db.select('SELECT track_id FROM crate_tracks'))
            r['track_id'],
        ];
        final r = await run(plan);
        expect(r.errors, isEmpty);
        expect(File(gonePath).existsSync(), isFalse);
        expect(File(pathOf(gone)).existsSync(), isTrue, reason: 'in the trash');
        expect(inCrate(), [kept]);
        expect(crate('One'), [keptPath]);
        expect(crate('Both'), [keptPath]);
        expect(ops.trashSize().$1, 1);
        final s = await runScan(cat);
        expect(
          (s.added, s.missing),
          (0, 0),
          reason: 'the trash is not scanned',
        );

        expect(ops.undo(r.batch!).$2, isEmpty);
        flushSeratoRelinks(cat, [serato]);
        expect(pathOf(gone), gonePath);
        expect(File(gonePath).existsSync(), isTrue);
        expect(inCrate(), [gone]);
        expect(crate('One'), [gonePath]);
        expect(crate('Both').toSet(), {gonePath, keptPath});

        // again, and this time for good
        final again = await run(plan);
        expect(ops.emptyTrash(), (1, 0));
        expect(File(gonePath).existsSync(), isFalse);
        expect(File(keptPath).existsSync(), isTrue);
        expect(
          Directory(p.join(music.path, trashFolder)).existsSync(),
          isFalse,
        );
        expect(
          ops.batches().firstWhere((b) => b.id == again.batch).canUndo,
          isFalse,
        );
      },
    );

    test('duplicates: the copy loses, and an intro is not ticked', () async {
      final plan = await planDuplicates(cat, ctx);
      final song = plan.steps.where((s) => s.group!.contains('Sunrise'));
      expect(song.map((s) => p.basename(s.keeper!)).toSet(), {
        'Lagos Lights - Sunrise Groove.mp3',
      });
      final intro = plan.steps.singleWhere((s) => s.group!.contains('Intro'));
      expect(intro.on, isFalse);
      expect(intro.warning, isNotNull);
    });

    test('rename from tags: capitals too, crates follow, undo', () async {
      final id = idOf('Lagos Lights - Sunrise Groove.mp3');
      LibraryService(cat).updateUserFields(
        [id],
        {'artist': 'LAGOS LIGHTS', 'title': 'Sunrise Groove (Extended Mix)'},
      );
      final plan = await planRename(cat, ctx, ids: {id});
      final r = await run(plan);
      expect(r.errors, isEmpty);
      expect(
        p.basename(pathOf(id)),
        'LAGOS LIGHTS - Sunrise Groove (Extended Mix).mp3',
      );
      expect((await planRename(cat, ctx, ids: {id})).steps, isEmpty);
      expect(ops.undo(r.batch!).$2, isEmpty);
      expect(p.basename(pathOf(id)), 'Lagos Lights - Sunrise Groove.mp3');
    });

    test('import copies with clean names, skips what is there', () async {
      final src = Directory(p.join(music.parent.path, 'Downloads', 'New'))
        ..createSync(recursive: true);
      final song = File(
        p.join(music.path, 'Lossless', 'untagged recording.wav'),
      );
      song.copySync(p.join(src.path, '01_New Artist_-_Brand New.wav'));
      File(p.join(music.path, 'Afrobeats', 'Lagos Lights - Sunrise Groove.mp3'))
          .copySync(p.join(src.path, 'already have this.mp3'));
      final plan = await planImport(cat, src.parent.path, music.path, ctx);
      expect(plan.steps, hasLength(1));
      expect(plan.notes.join(), contains('already in your library'));
      final r = await run(plan);
      expect(r.errors, isEmpty);
      final dest = p.join(music.path, 'New', 'New Artist - Brand New.wav');
      expect(File(dest).existsSync(), isTrue);
      expect(src.listSync(), hasLength(2), reason: 'originals stay');
      expect(
        (await planImport(cat, src.parent.path, music.path, ctx)).steps,
        isEmpty,
      );
      await runScan(cat);
      // undo: the copy goes to the trash, not away
      expect(ops.undo(r.batch!).$2, isEmpty);
      expect(File(dest).existsSync(), isFalse);
      expect(ops.trashSize().$1, 1);
      // and that can be undone as well
      final undone = ops.batches().first;
      expect(undone.tool, 'undo');
      expect(ops.undo(undone.id).$2, isEmpty);
      expect(File(dest).existsSync(), isTrue);
    });

    test('an import is not undone when the original is gone', () async {
      final src = Directory(p.join(music.parent.path, 'In'))..createSync();
      final f = File(p.join(music.path, 'Lossless', 'untagged recording.wav'))
          .copySync(p.join(src.path, 'Someone - Else.wav'));
      final r = await run(await planImport(cat, src.path, music.path, ctx));
      f.deleteSync();
      final (_, errors) = ops.undo(r.batch!);
      expect(errors.single, contains('original is gone'));
      expect(
        File(p.join(music.path, 'Someone - Else.wav')).existsSync(),
        isTrue,
      );
    });

    test(
      'clean up source: only what the library has; library refused',
      () async {
        final src = Directory(p.join(music.parent.path, 'In'))..createSync();
        final have = File(
          p.join(music.path, 'Afrobeats', 'Lagos Lights - Sunrise Groove.mp3'),
        ).copySync(p.join(src.path, 'x.mp3'));
        final other = File(
          p.join(music.path, 'Lossless', 'untagged recording.wav'),
        ).copySync(p.join(src.path, 'Someone - Else.wav'));
        final plan = await planCleanSource(cat, src.path, ctx);
        expect(plan.steps.single.from, have.path);
        final r = await run(plan);
        expect(r.errors, isEmpty);
        expect((have.existsSync(), other.existsSync()), (false, true));
        expect(ops.undo(r.batch!).$2, isEmpty);
        expect(have.existsSync(), isTrue);
        await expectLater(
          planCleanSource(cat, p.join(music.path, 'House'), ctx),
          throwsA(isA<FileOpException>()),
        );
      },
    );

    test(
      'convert: the track becomes the MP3 and back',
      () async {
        final id = idOf('Low Tide.flac');
        final flac = pathOf(id);
        SeratoLibrary(serato).save('Set', [flac]);
        final title = readMediaMeta(flac).title;
        final plan = await planConvert(cat, ctx, ids: {id});
        final r = await run(plan);
        expect(r.errors, isEmpty);
        final mp3 = p.setExtension(flac, '.mp3');
        expect(pathOf(id), mp3);
        final m = readMediaMeta(mp3);
        expect(m.title, title);
        // the average over the whole file, cover included
        expect(m.bitrateKbps, closeTo(320, 8));
        expect(File(flac).existsSync(), isFalse);
        expect(crate('Set'), [mp3]);
        final s = await runScan(cat);
        expect((s.added, s.missing), (0, 0));
        expect(ops.undo(r.batch!).$2, isEmpty);
        flushSeratoRelinks(cat, [serato]);
        expect(pathOf(id), flac);
        expect(File(flac).existsSync(), isTrue);
        expect(File(mp3).existsSync(), isFalse);
        expect(crate('Set'), [flac]);
      },
      skip: AudioSnippetService.locateFfmpeg() == null
          ? 'ffmpeg is not installed here'
          : false,
    );

    test('a failed conversion keeps the FLAC and leaves nothing', () async {
      final id = idOf('Low Tide.flac');
      final before = disk();
      final r = await runPlan(
        cat,
        await planConvert(cat, ctx, ids: {id}),
        ctx,
        dataDir: music.parent.path,
        ffmpeg: 'ffmpeg',
        run: (exe, args) async {
          File(args.last).writeAsBytesSync([1, 2, 3]);
          return ProcessResult(0, 1, '', 'broken');
        },
      );
      expect((r.done, r.errors.length), (0, 1));
      expect(disk(), before);
    });

    test('a step cut off by a crash is finished on the next start', () {
      final id = idOf('Lagos Lights - Sunrise Groove.mp3');
      final from = pathOf(id), to = p.join(music.path, 'moved.mp3');
      final b = ops.begin('folders', 'x');
      cat.db.execute(
        'INSERT INTO tool_ops(batch_id, op, track_id, from_path, to_path, status, at) '
        "VALUES (?,'move',?,?,?,'pending',0)",
        [b, id, from, to],
      );
      File(from).renameSync(to);
      ops.recover();
      expect(pathOf(id), to);
      expect(ops.undo(b).$2, isEmpty);
      expect(pathOf(id), from);
    });
  });

  test('through the app: plan, import, scan, undo', () async {
    final music = copyLibrary();
    final app = AppSession(
      dbPath: p.join(music.parent.path, 'data', 'c.sqlite3'),
      online: NoOnline(),
      secrets: MemorySecrets(),
      onlineFactory: noOnline,
      geminiFactory: fakeGemini,
    );
    addTearDown(() async {
      await app.close();
      music.parent.deleteSync(recursive: true);
    });
    app.settings.set('auto_prep', false);
    app.roots.add(music.path);
    await runScan(app.cat);
    final src = Directory(p.join(music.parent.path, 'In'))..createSync();
    File(p.join(music.path, 'Lossless', 'untagged recording.wav'))
        .copySync(p.join(src.path, 'Someone - Else.wav'));
    final plan = await app.planFiles(
      PlanRequest(FileTool.import, source: src.path, root: music.path),
    );
    final r = await app.runFiles(plan);
    expect(r.message, 'Imported 1 file.');
    expect(
      app.cat.db.select(
        "SELECT 1 FROM tracks WHERE file_name='Someone - Else.wav' AND presence='present'",
      ),
      hasLength(1),
    );
    expect(await app.undoFiles(r.batch!), contains('Undone'));
    expect(await app.emptyTrash(), contains('1 file for good'));
  });
}
