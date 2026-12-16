import 'dart:io';

import 'package:dj_assistant/app/session.dart';
import 'package:dj_assistant/core/accounts.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/main.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/ui/state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'screens_test.dart' show pages;

/// Presses every enabled button on every page, one at a time, then closes
/// whatever it opened. Escape answers "Cancel" in every confirm dialog and
/// system pickers answer "cancelled", so nothing destructive runs. Any
/// exception or layout error (an overflow, say) fails the test.
const _skip = [
  'Open folder', // the file manager
  'Open log folder',
  'Check now', // network
  'Install', // runs an installer
  'Restart', // restarts the app
  'My library', // the account menu (accounts_test covers it)
  'Play preview', // audio playback holds the file open on Windows
];

/// The text on a button, or its tooltip.
String _label(Element e) {
  final texts = [
    for (final t
        in find
            .descendant(
              of: find.byElementPredicate((x) => x == e),
              matching: find.byType(Text),
            )
            .evaluate())
      (t.widget as Text).data ??
          (t.widget as Text).textSpan?.toPlainText() ??
          '',
  ].where((x) => x.isNotEmpty);
  if (texts.isNotEmpty) return texts.join(' ');
  final w = e.widget;
  return w is IconButton ? (w.tooltip ?? 'icon button') : 'button';
}

bool _enabled(Widget w) => switch (w) {
  IconButton(:final onPressed) => onPressed != null,
  ButtonStyleButton(:final enabled) => enabled,
  _ => false,
};

void main() {
  late Directory dir, lib;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('dja_walk');
    lib = Directory(p.join(dir.path, 'Music'))..createSync();
    final src = Directory(p.join('test', 'fixtures', 'library'));
    for (final f in src.listSync(recursive: true).whereType<File>()) {
      final to = File(p.join(lib.path, p.relative(f.path, from: src.path)));
      to.parent.createSync(recursive: true);
      f.copySync(to.path);
    }
  });
  tearDown(() {
    // Windows can hold a file a moment longer; a temp folder left behind is
    // not what this test checks
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // left for the OS to clean up
    }
  });

  testWidgets('every button on every page can be pressed', (tester) async {
    final accounts = AccountsService.open(p.join(dir.path, 'data'));
    final container = ProviderContainer(
      overrides: [
        accountsProvider.overrideWithValue(accounts),
        sessionFactoryProvider.overrideWithValue(
          (db) => AppSession(
            dbPath: db,
            online: NoOnline(),
            secrets: MemorySecrets(),
          ),
        ),
      ],
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    final session = container.read(sessionProvider);
    await tester.runAsync(() async {
      RootsService(session.cat).add(lib.path);
      await runScan(session.cat);
    });
    container.read(versionProvider.notifier).bump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const DjAssistantApp(checkUpdates: false),
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/file_selector'),
      (call) async => null,
    );
    final problems = <String>[];
    var pressed = 0;
    final buttons = find.byWidgetPredicate(
      (w) => (w is IconButton || w is ButtonStyleButton) && _enabled(w),
    );

    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }

    void collect(String where) {
      for (
        Object? e = tester.takeException();
        e != null;
        e = tester.takeException()
      ) {
        problems.add('$where: ${'$e'.split('\n').first}');
      }
    }

    for (final page in pages) {
      container.read(viewProvider.notifier).go(page);
      await settle();
      final count = buttons.evaluate().length;
      for (var i = 0; i < count; i++) {
        container.read(viewProvider.notifier).go(page);
        await settle();
        final all = buttons.evaluate().toList();
        if (i >= all.length) break;
        final label = _label(all[i]);
        if (_skip.any(label.contains)) continue;
        final f = find.byWidget(all[i].widget).first;
        await tester.ensureVisible(f);
        await tester.pump();
        await tester.tap(f, warnIfMissed: false);
        await settle();
        collect('$page › $label');
        pressed++;
        for (var k = 0; k < 4; k++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump(const Duration(milliseconds: 80));
        }
        await settle();
        collect('$page › $label (closing)');
      }
    }
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    accounts.close();
    expect(pressed, greaterThan(50), reason: 'the walk found too few buttons');
    expect(problems, isEmpty, reason: problems.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 15)));
}
