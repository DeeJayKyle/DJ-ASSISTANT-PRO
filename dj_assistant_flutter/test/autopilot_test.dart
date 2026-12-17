import 'package:dj_assistant/core/autopilot.dart';
import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/cloud_cache.dart';
import 'package:dj_assistant/core/settings.dart';
import 'package:dj_assistant/core/suggestions.dart';
import 'package:dj_assistant/core/watcher.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:flutter_test/flutter_test.dart';

import 'library_test.dart' show addTrack;

void main() {
  late Catalogue c;
  setUp(() => c = Catalogue.inMemory());
  tearDown(() => c.close());

  String? field(int id, String col) =>
      c.db.select(
            'SELECT COALESCE(u.$col, t.$col) AS v FROM tracks t '
            'LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
            [id],
          ).first['v']
          as String?;

  test('on by default: confident fixes, folder watching', () {
    expect(autopilotOn(c), isTrue);
    expect(ApplyMode.of(c), ApplyMode.confident);
    expect(FolderWatcher(c).enabled, isTrue);
    final settings = SettingsService(c, MemorySecrets())
      ..set('autopilot', false);
    expect(ApplyMode.of(c), ApplyMode.review);
    expect(FolderWatcher(c).enabled, isFalse);
    expect(settings.all()['autopilot'], isFalse);
    // a mode or a watch switch chosen by hand wins over Autopilot
    settings
      ..set('autopilot', true)
      ..set('cloud_apply_mode', 'review')
      ..set('watch_enabled', false);
    expect(ApplyMode.of(c), ApplyMode.review);
    expect(FolderWatcher(c).enabled, isFalse);
  });

  test('a filled title or artist is never replaced automatically', () {
    final id = addTrack(c, 'a.mp3', title: 'Old Title', artist: 'Someone');
    final applied = suggestAndApply(
      c,
      id,
      {'title': 'New Title', 'genre': 'House'},
      source: 'Gemini Judge',
      evidence: 'test',
      confidence: 0.97,
      mode: ApplyMode.of(c),
    );
    expect(applied, 1);
    expect(field(id, 'title'), 'Old Title');
    expect(field(id, 'genre'), 'House');
    final waiting = SuggestionsService(c)
        .list(status: 'pending', trackId: id)
        .map((s) => s.field);
    expect(waiting, contains('title'));
    // with Autopilot off, "Apply confident fixes" works as before
    c.setSetting('autopilot', '0');
    suggestAndApply(
      c,
      id,
      {'title': 'New Title'},
      source: 'Gemini Judge',
      evidence: 'test',
      confidence: 0.97,
      mode: ApplyMode.confident,
    );
    expect(field(id, 'title'), 'New Title');
  });

  test('offline fixes fill empty fields as undoable automatic changes', () {
    final id = addTrack(c, 'Black Coffee - Drive.mp3');
    final n = autopilotLocalFixes(c);
    expect(n, greaterThan(0));
    expect(field(id, 'artist'), 'Black Coffee');
    expect(field(id, 'title'), 'Drive');
    final (undone, _) = SuggestionsService(c).undoAuto();
    expect(undone, n);
    expect(field(id, 'artist'), isNull);
    c.setSetting('autopilot', '0');
    expect(autopilotLocalFixes(c), 0);
  });

  test('waiting changes that agree are grouped for one decision', () {
    c.setSetting('autopilot', '0');
    final ids = [
      for (var i = 0; i < 3; i++) addTrack(c, 't$i.mp3', genre: 'Deep'),
    ];
    final one = addTrack(c, 'x.mp3', genre: 'techno');
    for (final id in ids) {
      insertSuggestion(
        c,
        id,
        'genre',
        'Deep',
        'Deep House',
        'Deezer',
        'e',
        0.8,
      );
    }
    insertSuggestion(c, one, 'genre', 'techno', 'Techno', 'Deezer', 'e', 0.8);
    final svc = SuggestionsService(c);
    final groups = svc.pendingGroups();
    expect(groups, hasLength(1));
    expect((groups.single.value, groups.single.count), ('Deep House', 3));
    final (ok, failed) = svc.acceptMany(svc.groupIds(groups.single));
    expect((ok, failed), (3, 0));
    expect(field(ids.first, 'genre'), 'Deep House');
    expect(svc.pendingGroups(), isEmpty);
  });
}
