import 'package:file_selector/file_selector.dart' show getDirectoryPath;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../services/cloud/audio_snippet_service.dart';
import '../services/files/file_tools.dart';
import 'format.dart';
import 'state.dart';
import 'theme.dart';
import 'tools_state.dart';
import 'widgets.dart';

/// The page of one file tool.
class ToolScreen extends StatelessWidget {
  const ToolScreen(this.tool, {super.key});
  final FileTool tool;
  @override
  Widget build(BuildContext context) => PageFrame(
    title: tool.title,
    subtitle: tool.what,
    scroll: false,
    child: ToolBody(tool),
  );
}

/// One file tool, step by step: choose, preview with a tick per file,
/// confirm, result with Undo. No file changes before the confirm.
class ToolBody extends ConsumerWidget {
  const ToolBody(this.tool, {super.key});
  final FileTool tool;

  bool get _usesFolder =>
      tool == FileTool.import || tool == FileTool.cleanSource;
  bool get _usesNames => tool == FileTool.import || tool == FileTool.rename;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(toolsProvider)[tool]!;
    final session = ref.watch(sessionProvider);
    final roots = ref.watch(rootsProvider);
    final tools = ref.read(toolsProvider.notifier);
    ref.watch(settingsProvider);
    if (roots.isEmpty) {
      return EmptyState(
        icon: Icons.library_music_outlined,
        title: 'Choose your library folder first',
        message:
            'This is the folder your music lives in. Tools copy, rename and '
            'sort files inside it.',
        action: FilledButton.icon(
          onPressed: () => ref.read(viewProvider.notifier).go('activity'),
          icon: const Icon(Icons.create_new_folder_outlined),
          label: const Text('Add a music folder'),
        ),
      );
    }
    final root = st.root != null && roots.any((r) => r.path == st.root)
        ? st.root!
        : roots.first.path;
    final hasKey = session.secrets.get('gemini') != null;
    final ai = _usesNames && st.ai && hasKey;
    final plan = st.plan;
    final busy = st.busy != null;

    void start() => tools.plan(
      tool,
      PlanRequest(tool, source: st.source, root: root, ai: ai, keep: st.keep),
    );

    final setup = Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_usesFolder)
            _Folder(
              label: tool == FileTool.import
                  ? 'Folder with new music'
                  : 'Folder to clean up',
              path: st.source,
              onPick: busy
                  ? null
                  : () async {
                      final dir = await getDirectoryPath();
                      if (dir != null) tools.choose(tool, source: dir);
                    },
            ),
          if (tool == FileTool.import) ...[
            const SizedBox(height: Space.x3),
            DropdownButtonFormField<String>(
              key: ValueKey(root),
              initialValue: root,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Copy into'),
              items: [
                for (final r in roots)
                  DropdownMenuItem(
                    value: r.path,
                    child: Text(r.path, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: busy ? null : (v) => tools.choose(tool, root: v),
            ),
          ],
          if (_usesNames)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Read file names with Gemini'),
              subtitle: Text(
                hasKey
                    ? 'Handles messy names. Only the names are sent, never the music.'
                    : 'Add a free Gemini API key on the Analyse page to use this. Without it, ${tool == FileTool.rename ? 'names are built from the artist and title in your library' : 'names are read by the built-in rules'}.',
              ),
              value: ai,
              onChanged: busy || !hasKey
                  ? null
                  : (v) => tools.choose(tool, ai: v),
            ),
          if (tool == FileTool.convert)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep the FLAC files'),
              subtitle: const Text(
                'Off: each FLAC goes to the trash once its MP3 has been checked.',
              ),
              value: st.keep,
              onChanged: busy ? null : (v) => tools.choose(tool, keep: v),
            ),
          if (tool == FileTool.convert &&
              AudioSnippetService.locateFfmpeg() == null)
            const HintText(
              'ffmpeg was not found, so nothing can be converted. Reinstall DJ Assistant to get it back.',
              icon: Icons.warning_amber,
            ),
          if (_usesFolder || _usesNames || tool == FileTool.convert)
            const SizedBox(height: Space.x3),
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: busy || (_usesFolder && st.source == null)
                    ? null
                    : start,
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: Text(plan == null ? 'Preview' : 'Check again'),
              ),
              if (tool == FileTool.import && st.source != null)
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final msg = await guard(
                            () => session.importMusic([st.source!]),
                            bump: ref,
                          );
                          if (msg != null) toast(msg);
                        },
                  child: const Text('Use this folder where it is'),
                ),
              Text(
                'Nothing changes until you confirm.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: setup),
              const SliverToBoxAdapter(child: gap),
              if (busy) SliverToBoxAdapter(child: _Busy(st.busy!, tool)),
              if (st.result case final r?)
                SliverToBoxAdapter(child: _Result(r)),
              if (plan != null && !busy) ..._preview(context, ref, plan),
            ],
          ),
        ),
        if (plan != null && !busy && plan.steps.isNotEmpty)
          _Confirm(tool: tool, plan: plan),
      ],
    );
  }

  List<Widget> _preview(BuildContext context, WidgetRef ref, FilePlan plan) {
    // headings and files in one lazy list, so ten thousand stay quick
    final rows = <Object>[];
    String? group;
    for (final s in plan.steps) {
      if (s.group != null && s.group != group) {
        group = s.group;
        rows.add(s.group == '.' ? 'Library folder' : s.group!);
      }
      rows.add(s);
    }
    return [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (plan.steps.isEmpty)
              const EmptyState(
                icon: Icons.check_circle_outline,
                title: 'Nothing to do',
                message: 'No file needs this tool right now.',
              ),
            for (final n in plan.notes)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.x1),
                child: HintText(n, icon: Icons.info_outline),
              ),
          ],
        ),
      ),
      SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, i) => switch (rows[i]) {
          final FileStep s => _Step(s, tool),
          final x => Padding(
            padding: const EdgeInsets.fromLTRB(0, Space.x3, 0, Space.x1),
            child: SectionLabel('$x'),
          ),
        },
      ),
    ];
  }
}

class _Folder extends StatelessWidget {
  const _Folder({required this.label, required this.path, this.onPick});
  final String label;
  final String? path;
  final VoidCallback? onPick;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: InputDecorator(
          decoration: InputDecoration(labelText: label),
          child: Text(
            path ?? 'Choose a folder, or drop one on the window',
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
      const SizedBox(width: Space.x2),
      OutlinedButton(onPressed: onPick, child: const Text('Browse…')),
    ],
  );
}

/// The running job, with Cancel.
class _Busy extends ConsumerWidget {
  const _Busy(this.what, this.tool);
  final String what;
  final FileTool tool;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(progressTickProvider);
    final s = ref.watch(sessionProvider);
    final j = s.jobs.status('files');
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ProgressLine(
            label: what == 'plan' ? 'Checking your files…' : tool.title,
            done: j.done,
            total: j.total,
            message: j.message,
          ),
          const SizedBox(height: Space.x2),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () => s.jobs.cancel('files'),
              child: const Text('Cancel'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Step extends ConsumerStatefulWidget {
  const _Step(this.step, this.tool);
  final FileStep step;
  final FileTool tool;
  @override
  ConsumerState<_Step> createState() => _StepState();
}

class _StepState extends ConsumerState<_Step> {
  @override
  Widget build(BuildContext context) {
    ref.watch(_ticksProvider);
    final t = DjTokens.of(context);
    final s = widget.step;
    final from = p.basename(s.from);
    final to = s.to == null ? null : p.basename(s.to!);
    final small = Theme.of(context).textTheme.bodySmall;
    return CheckboxListTile(
      value: s.on,
      onChanged: (v) {
        s.on = v ?? false;
        ref.read(_ticksProvider.notifier).bump();
      },
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(
        to != null && to != from && widget.tool != FileTool.genreFolders
            ? to
            : from,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (to != null && to != from)
            Text('from $from', style: small, overflow: TextOverflow.ellipsis),
          if (widget.tool == FileTool.duplicates)
            Text(
              p.relative(s.from, from: s.base),
              style: small,
              overflow: TextOverflow.ellipsis,
            ),
          if (s.note != null) Text(s.note!, style: small),
          if (s.warning != null)
            Text(s.warning!, style: small?.copyWith(color: t.warn)),
        ],
      ),
      secondary: Text(fmtBytes(s.size), style: small),
    );
  }
}

/// Bumped when a tick changes, so the counts follow.
final _ticksProvider = NotifierProvider<Version, int>(Version.new);

class _Confirm extends ConsumerWidget {
  const _Confirm({required this.tool, required this.plan});
  final FileTool tool;
  final FilePlan plan;

  static String _verb(FileTool t) => switch (t) {
    FileTool.import => 'Import',
    FileTool.cleanSource || FileTool.duplicates => 'Move to trash',
    FileTool.rename => 'Rename',
    FileTool.genreFolders => 'Move',
    FileTool.convert => 'Convert',
  };

  Future<void> _go(BuildContext context, WidgetRef ref) async {
    final n = plan.chosen.length;
    final files = plural(n, 'file');
    final (what, then) = switch (tool) {
      FileTool.import => (
        'Import $files?',
        '${fmtBytes(plan.bytes)} is copied into your library. The originals stay where they are.',
      ),
      FileTool.cleanSource => (
        'Move $files to the trash?',
        'They leave ${plan.steps.first.base}. The copies in your library stay, and Serato crates point to those.',
      ),
      FileTool.duplicates => (
        'Move $files to the trash?',
        'The best copy of each song stays, and your crates and Serato get that one.',
      ),
      FileTool.rename => (
        'Rename $files?',
        'Your crates and Serato follow the new names.',
      ),
      FileTool.genreFolders => (
        'Move $files into genre folders?',
        'Your crates and Serato follow. Folders left empty are removed.',
      ),
      FileTool.convert => (
        'Convert $files to MP3?',
        plan.keep ? 'The FLACs stay next to the new MP3s.' : 'Each FLAC goes to the trash after its MP3 has been checked. Your crates and Serato follow to the MP3.',
      ),
    };
    final ok = await confirm(
      context,
      title: what,
      message:
          '$then\n\n${tool.movesFiles ? 'Serato DJ must be closed. ' : ''}You can undo this under History & trash.',
      ok: '${_verb(tool)} $n',
    );
    if (ok) await ref.read(toolsProvider.notifier).run(tool);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(_ticksProvider);
    final t = DjTokens.of(context);
    final n = plan.chosen.length;
    void all(bool on) {
      for (final s in plan.steps) {
        s.on = on && s.warning == null;
      }
      ref.read(_ticksProvider.notifier).bump();
    }

    return Container(
      padding: const EdgeInsets.only(top: Space.x3),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.line)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.x3,
        runSpacing: Space.x2,
        children: [
          Text(
            '${fmtNumber(n)} of ${plural(plan.steps.length, 'file')} · ${fmtBytes(plan.bytes)}',
          ),
          Wrap(
            spacing: Space.x2,
            children: [
              TextButton(
                onPressed: () => all(true),
                child: const Text('Tick all safe'),
              ),
              TextButton(
                onPressed: () => all(false),
                child: const Text('Untick all'),
              ),
              TextButton(
                onPressed: () => ref.read(toolsProvider.notifier).reset(tool),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: n == 0 ? null : () => _go(context, ref),
                child: Text('${_verb(tool)} ${fmtNumber(n)}…'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Result extends ConsumerWidget {
  const _Result(this.r);
  final FileToolResult r;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DjTokens.of(context);
    return Panel(
      title: r.message,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final e in r.errors.take(50))
            Text(e, style: TextStyle(color: t.danger)),
          if (r.errors.length > 50) Text('…and ${r.errors.length - 50} more'),
          const SizedBox(height: Space.x2),
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            children: [
              if (r.batch != null)
                OutlinedButton.icon(
                  onPressed: () async {
                    final said = await undoFiles(ref, r.batch!);
                    if (said) ref.read(toolsProvider.notifier).reset(r.tool);
                  },
                  icon: const Icon(Icons.undo, size: 18),
                  label: const Text('Undo'),
                ),
              TextButton(
                onPressed: () => ref.read(viewProvider.notifier).go('history'),
                child: const Text('History & trash'),
              ),
              TextButton(
                onPressed: () => ref.read(toolsProvider.notifier).reset(r.tool),
                child: const Text('Done'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Undoes a run and says how it went. True when it ran.
Future<bool> undoFiles(WidgetRef ref, int batch) async {
  final said = await guard(
    () => ref.read(sessionProvider).undoFiles(batch),
    bump: ref,
  );
  if (said != null) toast(said);
  return said != null;
}
