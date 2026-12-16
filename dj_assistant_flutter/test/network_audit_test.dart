import 'dart:io';

import 'package:dj_assistant/app/session.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/services/cloud/online_metadata_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

/// Network audit: every online lookup is opt-in. With the settings a new
/// library starts with, nothing leaves the computer (Gemini included) — the
/// only exception is the update check, which sends only the app version.
/// Every metadata request goes through [HttpOnline], so a counting HTTP
/// client sees all of them.
void main() {
  late Directory music;
  late AppSession app;
  final sent = <Uri>[];
  late HttpOnline online;

  setUp(() async {
    sent.clear();
    final client = MockClient((r) async {
      sent.add(r.url);
      return http.Response('{}', 200);
    });
    online = HttpOnline(client: client);
    music = copyLibrary();
    app = AppSession(
      dbPath: p.join(music.parent.path, 'catalogue.sqlite3'),
      online: online,
      secrets: MemorySecrets(),
    );
    app.roots.add(music.path);
    await runScan(app.cat);
  });

  tearDown(() async {
    await app.close();
    music.parent.deleteSync(recursive: true);
  });

  test('a new library has every online service off except update checks', () {
    final on = [
      for (final s in app.settings.services())
        if (s['enabled'] == true) s['id'],
    ];
    expect(on, ['updates']);
  });

  test('lookups send nothing until a service is turned on', () async {
    final lib = OnlineMetadataService.forCatalogue(
      app.cat,
      online,
      app.secrets,
    );
    expect(lib.isEmpty, isTrue);
    final r = await lib.lookup('Daft Punk', 'Aerodynamic');
    expect(r.candidates, isEmpty);
    await pumpEventQueue();
    expect(sent, isEmpty);
    expect(app.gemini, isNull, reason: 'Gemini is off until switched on');
  });

  test('turning a service on is what allows its requests', () async {
    app.settings.setService('musicbrainz', true);
    final lib = OnlineMetadataService.forCatalogue(
      app.cat,
      online,
      app.secrets,
    );
    await lib.lookup('Daft Punk', 'Aerodynamic');
    expect(sent, isNotEmpty);
    expect(sent.every((u) => u.host == 'musicbrainz.org'), isTrue);
  });

  test('Gemini needs both its switch and a key', () {
    app.settings.setService('gemini', true);
    expect(app.gemini, isNull);
    app.settings.setSecret('gemini', 'AIzaTestKey123');
    expect(app.gemini, isNotNull);
    app.settings.setService('gemini', false);
    expect(app.gemini, isNull);
  });
}
