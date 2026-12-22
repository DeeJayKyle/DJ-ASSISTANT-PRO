import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/files/file_tools.dart';
import 'state.dart';

/// Where a file tool is: set up, checking, ready to review, running, done.
@immutable
class ToolState {
  const ToolState({
    this.source,
    this.root,
    this.ai = true,
    this.keep = false,
    this.busy,
    this.plan,
    this.result,
  });

  /// Import and Clean up: the chosen folder; Import: the library folder.
  final String? source, root;

  /// Let Gemini read the file names; Convert: keep the FLACs.
  final bool ai, keep;

  /// "plan" while checking, "run" while files change.
  final String? busy;
  final FilePlan? plan;
  final FileToolResult? result;

  ToolState copyWith({String? source, String? root, bool? ai, bool? keep}) =>
      ToolState(
        source: source ?? this.source,
        root: root ?? this.root,
        ai: ai ?? this.ai,
        keep: keep ?? this.keep,
      );

  ToolState at({String? busy, FilePlan? plan, FileToolResult? result}) =>
      ToolState(
        source: source,
        root: root,
        ai: ai,
        keep: keep,
        busy: busy,
        plan: plan,
        result: result,
      );
}

/// The six tools' states. Kept outside the pages, so a plan is still there
/// after looking something up elsewhere. Another account starts afresh.
class ToolsNotifier extends Notifier<Map<FileTool, ToolState>> {
  @override
  Map<FileTool, ToolState> build() {
    ref.watch(sessionProvider);
    return {for (final t in FileTool.values) t: const ToolState()};
  }

  void _set(FileTool tool, ToolState s) => state = {...state, tool: s};

  /// Changes a choice; a plan made with the old choices is dropped.
  void choose(
    FileTool tool, {
    String? source,
    String? root,
    bool? ai,
    bool? keep,
  }) {
    if (state[tool]!.busy != null) return;
    _set(
      tool,
      state[tool]!.copyWith(source: source, root: root, ai: ai, keep: keep),
    );
  }

  /// Back to the set-up step.
  void reset(FileTool tool) => _set(tool, state[tool]!.at());

  /// Works out what would change; nothing is touched.
  Future<void> plan(FileTool tool, PlanRequest request) async {
    final session = ref.read(sessionProvider);
    _set(tool, state[tool]!.at(busy: 'plan'));
    final plan = await guard(() => session.planFiles(request));
    if (!ref.mounted || !identical(session, ref.read(sessionProvider))) return;
    _set(tool, state[tool]!.at(plan: plan));
  }

  /// Carries out the ticked steps.
  Future<void> run(FileTool tool) async {
    final session = ref.read(sessionProvider);
    final plan = state[tool]!.plan;
    if (plan == null) return;
    _set(tool, state[tool]!.at(busy: 'run', plan: plan));
    final result = await guard(() => session.runFiles(plan));
    if (!ref.mounted || !identical(session, ref.read(sessionProvider))) return;
    // refused (Serato open, …): the plan stays, ready to try again
    _set(
      tool,
      state[tool]!.at(plan: result == null ? plan : null, result: result),
    );
    ref.read(versionProvider.notifier).bump();
  }
}

final toolsProvider = NotifierProvider<ToolsNotifier, Map<FileTool, ToolState>>(
  ToolsNotifier.new,
);
