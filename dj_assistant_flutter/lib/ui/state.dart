import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../app/session.dart';
import '../core/accounts.dart';
import '../core/crates.dart';
import '../core/limits.dart';
import '../core/library_edit.dart';
import '../core/roots.dart';
import '../core/undo.dart';
import 'activity_log.dart';

/// Where 1.x keeps its data (Tauri's app data folder for
/// `com.deejaykyle.djassistant`), so 2.0 opens the same catalogues.
String defaultDataDir() {
  final env = Platform.environment;
  const id = 'com.deejaykyle.djassistant';
  if (Platform.isWindows) return p.join(env['APPDATA'] ?? '.', id);
  if (Platform.isMacOS) {
    return p.join(env['HOME'] ?? '.', 'Library', 'Application Support', id);
  }
  return p.join(
    env['XDG_DATA_HOME'] ?? p.join(env['HOME'] ?? '.', '.local', 'share'),
    id,
  );
}

/// Overridden at start-up (main) and in tests.
final accountsProvider = Provider<AccountsService>(
  (ref) => throw UnimplementedError('accountsProvider is set in main'),
);

/// How sessions are made (tests inject fakes for the online services).
final sessionFactoryProvider = Provider<AppSession Function(String dbPath)>(
  (ref) =>
      (dbPath) => AppSession(dbPath: dbPath),
);

class SessionNotifier extends Notifier<AppSession> {
  @override
  AppSession build() {
    final accounts = ref.watch(accountsProvider);
    if (accounts.currentId == null) accounts.create('My library');
    final s = ref.read(sessionFactoryProvider)(
      accounts.cataloguePath(accounts.currentId!),
    );
    accounts.isBusy = () =>
        s.jobs.all().any((j) => j.state == 'running' || j.state == 'paused') ||
        (s.lastScan?.state == 'running');
    ref.onDispose(s.close);
    if (s.watcher.enabled) s.watcher.start();
    return s;
  }

  /// Empties the open account: library, crates, analysis, changes and
  /// settings. Music files and Serato's files are not touched.
  Future<void> resetAccount() async {
    final accounts = ref.read(accountsProvider);
    final id = accounts.currentId;
    await state.close();
    if (id != null) accounts.wipeAccount(id);
    ref.invalidateSelf();
  }

  /// Deletes all app data (every account) and starts again from nothing.
  Future<void> resetEverything() async {
    final accounts = ref.read(accountsProvider);
    await state.close();
    accounts.wipeAll();
    ref.invalidateSelf();
  }

  /// Opens another account (closing this one).
  void switchTo(String id) {
    ref.read(accountsProvider).switchTo(id);
    ref.invalidateSelf();
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, AppSession>(
  SessionNotifier.new,
);

/// Bumped after every change so screens re-read the catalogue.
class Version extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

final versionProvider = NotifierProvider<Version, int>(Version.new);

/// Ticks while a scan or a background job runs (the shell polls them), so
/// progress bars and Pause/Resume buttons follow along without re-reading
/// the whole catalogue the way a [versionProvider] bump does.
final progressTickProvider = NotifierProvider<Version, int>(Version.new);

/// A background job's name for people ("analysis" → "Audio analysis").
String jobName(String kind) => switch (kind) {
  'online' => 'Online analysis',
  'analysis' => 'Audio analysis',
  'serato_sync' => 'Reading Serato BPM and key',
  'file_sync' => 'Writing to music files',
  'hash' => 'Fingerprinting files',
  'files' => 'File tool',
  'cover_art' => 'Cover art',
  'transcode_check' => 'Fake bitrate check',
  _ => kind.isEmpty ? kind : kind[0].toUpperCase() + kind.substring(1),
};

/// Which screen is open: an id ("library", "crate", "root", "studio:dj"…)
/// with the crate or folder it shows.
@immutable
class AppView {
  const AppView(this.id, {this.crateId, this.rootId, this.params});
  final String id;
  final int? crateId, rootId;
  final Map<String, Object?>? params;
  @override
  bool operator ==(Object other) =>
      other is AppView &&
      other.id == id &&
      other.crateId == crateId &&
      other.rootId == rootId;
  @override
  int get hashCode => Object.hash(id, crateId, rootId);
}

class ViewNotifier extends Notifier<AppView> {
  final _back = <AppView>[], _forward = <AppView>[];
  static const _limit = 50;

  @override
  AppView build() => const AppView('home');

  bool get canGoBack => _back.isNotEmpty;
  bool get canGoForward => _forward.isNotEmpty;

  void go(
    String id, {
    int? crateId,
    int? rootId,
    Map<String, Object?>? params,
  }) {
    final next = AppView(id, crateId: crateId, rootId: rootId, params: params);
    if (next == state) {
      state = next; // same page: refresh its parameters only
      return;
    }
    _back.add(state);
    if (_back.length > _limit) _back.removeAt(0);
    _forward.clear();
    state = next;
  }

  /// The previous page (Alt+Left, the mouse's back button).
  void back() {
    if (_back.isEmpty) return;
    _forward.add(state);
    state = _back.removeLast();
  }

  /// The page left by [back] (Alt+Right, the mouse's forward button).
  void forward() {
    if (_forward.isEmpty) return;
    _back.add(state);
    state = _forward.removeLast();
  }
}

final viewProvider = NotifierProvider<ViewNotifier, AppView>(ViewNotifier.new);

/// What the Library shows: free text, rule filters and sort.
@immutable
class LibraryQuery {
  const LibraryQuery({
    this.text = '',
    this.filters,
    this.sort,
    this.desc = false,
    this.label,
  });
  final String text;
  final Map<String, Object?>? filters;
  final String? sort, label;
  final bool desc;
  LibraryQuery copyWith({
    String? text,
    Map<String, Object?>? filters,
    bool clearFilters = false,
    String? sort,
    bool? desc,
  }) => LibraryQuery(
    text: text ?? this.text,
    filters: clearFilters ? null : (filters ?? this.filters),
    sort: sort ?? this.sort,
    desc: desc ?? this.desc,
    label: label,
  );
}

/// The Library's search, filters and sort, kept per account in the
/// `ui_prefs` setting so the Tracks page reopens the way it was left.
class LibraryQueryNotifier extends Notifier<LibraryQuery> {
  @override
  LibraryQuery build() {
    final m = uiPref(ref.watch(sessionProvider), 'library');
    if (m is! Map) return const LibraryQuery();
    final f = m['filters'];
    return LibraryQuery(
      text: m['text'] is String ? m['text'] as String : '',
      filters: f is Map ? f.cast<String, Object?>() : null,
      sort: m['sort'] is String ? m['sort'] as String : null,
      desc: m['desc'] == true,
    );
  }

  void set(LibraryQuery q) {
    state = q;
    setUiPref(ref.read(sessionProvider), 'library', {
      'text': q.text,
      'filters': ?q.filters,
      'sort': ?q.sort,
      'desc': q.desc,
    });
  }
}

/// One remembered value from the account's `ui_prefs` setting.
Object? uiPref(AppSession s, String key) {
  try {
    final p = s.settings.all()['ui_prefs'];
    return p is Map ? p[key] : null;
  } on Object {
    return null;
  }
}

/// Remembers [value] under [key] in `ui_prefs` (null forgets it). A value too
/// large for the setting is not remembered; nothing else is affected.
void setUiPref(AppSession s, String key, Object? value) {
  try {
    final p = <String, Object?>{
      ...((s.settings.all()['ui_prefs'] as Map?) ?? const {})
          .cast<String, Object?>(),
    };
    value == null ? p.remove(key) : p[key] = value;
    s.settings.set('ui_prefs', p);
  } on Object {
    // too large or the database is busy: just not remembered
  }
}

final libraryQueryProvider =
    NotifierProvider<LibraryQueryNotifier, LibraryQuery>(
      LibraryQueryNotifier.new,
    );

// ---- data, re-read whenever the version is bumped

final statsProvider = Provider<Map<String, int>>((ref) {
  ref.watch(versionProvider);
  return ref.watch(sessionProvider).library.stats();
});

final cratesProvider = Provider<List<Crate>>((ref) {
  ref.watch(versionProvider);
  return ref.watch(sessionProvider).crates.list();
});

final rootsProvider = Provider<List<Root>>((ref) {
  ref.watch(versionProvider);
  return ref.watch(sessionProvider).roots.list();
});

final settingsProvider = Provider<Map<String, Object?>>((ref) {
  ref.watch(versionProvider);
  return ref.watch(sessionProvider).settings.all();
});

final pendingSuggestionsProvider = Provider<int>((ref) {
  ref.watch(versionProvider);
  return ref.watch(sessionProvider).suggestions.counts()['pending'] ?? 0;
});

final onlineOnProvider = Provider<List<String>>((ref) {
  ref.watch(versionProvider);
  return [
    for (final s in ref.watch(sessionProvider).settings.services())
      if (s['enabled'] == true && s['id'] != 'updates') s['name']! as String,
  ];
});

// ---- messages

final messengerKey = GlobalKey<ScaffoldMessengerState>();

/// A short message at the bottom of the window. With [undo] it carries an
/// Undo button (and stays a little longer so there is time to press it).
void toast(String message, {bool error = false, VoidCallback? undo}) {
  logActivity(message, error: error);
  final m = messengerKey.currentState;
  if (m == null) return;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? const Color(0xFF8E2C2C) : null,
        duration: Duration(milliseconds: error || undo != null ? 6500 : 3400),
        action: undo == null
            ? null
            : SnackBarAction(label: 'Undo', onPressed: undo),
      ),
    );
}

/// Runs [change] after taking [snapshot], then shows [done] with an Undo
/// button that puts back what the snapshot saw.
Future<void> undoable(
  WidgetRef ref,
  UndoSnapshot Function() snapshot,
  void Function() change,
  String done,
) async {
  final snap = await guard(snapshot);
  if (snap == null) return;
  final ok = await guard(() {
    change();
    return true;
  }, bump: ref);
  if (ok != true) return;
  toast(
    done,
    undo: () => guard(snap.restore, done: 'Undone.', bump: ref),
  );
}

/// Runs [f]; shows the error message as a toast instead of throwing. Returns
/// null when it failed.
Future<T?> guard<T>(
  FutureOr<T> Function() f, {
  String? done,
  WidgetRef? bump,
}) async {
  try {
    final r = await f();
    if (done != null) toast(done);
    bump?.read(versionProvider.notifier).bump();
    return r;
  } on Object catch (e) {
    toast(_plain(e), error: true);
    return null;
  }
}

String _plain(Object e) {
  final s = '$e';
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

/// Rows shown in long lists (Settings → Limits); null shows them all.
int? listRows(WidgetRef ref) =>
    limitOf(ref.read(sessionProvider).cat, 'list_rows');

/// A limit from Settings → Limits for [key]; null means no limit.
int? userLimit(WidgetRef ref, String key) =>
    limitOf(ref.read(sessionProvider).cat, key);
