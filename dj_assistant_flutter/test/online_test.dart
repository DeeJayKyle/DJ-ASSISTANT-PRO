import 'dart:io';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/library.dart';
import 'package:dj_assistant/core/library_edit.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

void main() {
  late Directory music;
  late Catalogue cat;
  late String dbPath;
  setUp(() async {
    music = copyLibrary();
    dbPath = p.join(music.parent.path, 'catalogue.sqlite3');
    cat = Catalogue.open(dbPath);
    RootsService(cat).add(music.path);
  });
  tearDown(() {
    cat.close();
    music.parent.deleteSync(recursive: true);
  });

  int idOf(String f) =>
      cat.db.select('SELECT id FROM tracks WHERE file_name=?', [f]).first['id']
          as int;

  test('requests to one service are spaced apart', () async {
    final at = <DateTime>[];
    final o = HttpOnline(
      client: MockClient((req) async {
        at.add(DateTime.now());
        return http.Response('{}', 200);
      }),
    );
    await Future.wait([o.ytmusicSongs('a'), o.ytmusicVideos('b')]);
    expect(at[1].difference(at[0]).inMilliseconds, greaterThanOrEqualTo(140));
  });

  test('library edits keep working alongside lookups', () async {
    await runScan(cat);
    final id = idOf('Lagos Lights - Sunrise Groove.mp3');
    LibraryService(cat).updateUserFields([id], {'year': 2001});
    expect(LibraryService(cat).row(id)!.year, 2001);
  });
}
