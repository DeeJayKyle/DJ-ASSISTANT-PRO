import 'package:flutter/material.dart';

import '../services/files/file_tools.dart' show FileTool;
import 'analyse_screen.dart';
import 'backups_screen.dart';
import 'crate_templates_screen.dart';
import 'crates_screen.dart';
import 'discovery_screen.dart';
import 'duplicates_screen.dart';
import 'history_screen.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'library_tools.dart';
import 'serato_crates_screen.dart';
import 'settings_screen.dart';
import 'state.dart';
import 'tools_screen.dart';

/// The page for a view id. Pages that are tabs of a hub (see hubs.dart) are
/// wrapped in its HubScope by the shell.
Widget screenFor(AppView v) => switch (v.id) {
  'crate' => LibraryScreen(
    key: ValueKey('crate${v.crateId}'),
    crateId: v.crateId,
  ),
  'root' => LibraryScreen(key: ValueKey('root${v.rootId}'), rootId: v.rootId),
  'home' => const HomeScreen(),
  'crates' => const CratesScreen(),
  'serato' => const SeratoCratesScreen(),
  'activity' => const ActivityScreen(),
  'health' => HealthScreen(fix: v.params?['fix'] as String?),
  'analyse' => const AnalyseScreen(),
  'suggestions' => const SuggestionsScreen(),
  'duplicates' => const DuplicatesScreen(),
  'discovery' => const DiscoveryScreen(),
  'settings' => const SettingsScreen(),
  'backups' => const BackupsScreen(),
  'import' => const ToolScreen(FileTool.import),
  'clean' => const ToolScreen(FileTool.cleanSource),
  'rename' => const ToolScreen(FileTool.rename),
  'convert' => const ToolScreen(FileTool.convert),
  'folders' => const ToolScreen(FileTool.genreFolders),
  'history' => const HistoryScreen(),
  'templates' => const CrateTemplatesScreen(),
  _ => const LibraryScreen(key: ValueKey('library')),
};
