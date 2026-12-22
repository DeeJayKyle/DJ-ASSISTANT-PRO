import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/file_ops.dart';
import 'format.dart';
import 'state.dart';
import 'theme.dart';
import 'tools_screen.dart' show undoFiles;
import 'widgets.dart';

/// Backups & Settings → History & trash: every run of a file tool, with
/// Undo, and the trash, which only the DJ empties.
class HistoryScreen extends ConsumerWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(sessionProvider);
    ref.watch(versionProvider);
    ref.watch(progressTickProvider);
    final t = DjTokens.of(context);
    final ops = FileOps(s.cat);
    final all = ops.batches();
    final (files, bytes) = ops.trashSize();
    final waiting = seratoRelinksQueued(s.cat);
    final busy = s.filesBusy;

    Future<void> empty([ToolBatch? b]) async {
      final n = b?.trashed ?? files;
      if (!await confirm(
        context,
        title: 'Delete ${plural(n, 'file')} for good?',
        message:
            '${b == null ? 'Everything in the trash' : 'What “${b.title}” put in the trash'} is deleted from your disk and can never be undone.',
        ok: 'Delete for good',
        danger: true,
      )) {
        return;
      }
      final said = await guard(() => s.emptyTrash(b?.id), bump: ref);
      if (said != null) toast(said);
    }

    return PageFrame(
      title: 'History & trash',
      subtitle:
          'Every run of Import, Clean up, Rename, Genre folders, Convert and '
          'Duplicates. Undo puts files, names, crates and Serato back. '
          'Changes to tags are under Changes.',
      actions: [
        OutlinedButton.icon(
          onPressed: files == 0 || busy ? null : empty,
          icon: const Icon(Icons.delete_forever_outlined, size: 18),
          label: Text(
            files == 0
                ? 'Trash is empty'
                : 'Empty trash (${fmtNumber(files)}, ${fmtBytes(bytes)})',
          ),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (waiting > 0) ...[
            HintText(
              '${plural(waiting, 'moved file')} still to be updated in Serato. Close Serato DJ and it happens by itself.',
              icon: Icons.album_outlined,
            ),
            gap,
          ],
          if (all.isEmpty)
            const EmptyState(
              icon: Icons.history,
              title: 'Nothing yet',
              message:
                  'When a tool copies, moves, renames or trashes files, it is '
                  'listed here so you can undo it.',
            )
          else
            Panel(
              child: Column(
                children: [
                  for (final b in all.take(500))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        b.undoneAt != null ? Icons.undo : Icons.check,
                        color: b.undoneAt != null ? t.faint : t.ok,
                      ),
                      title: Text(b.title),
                      subtitle: Text(
                        [
                          fmtDateTime(b.at),
                          if (b.undoneAt != null)
                            'undone'
                          else ...[
                            plural(b.done, 'step'),
                            if (b.trashed > 0) '${b.trashed} in the trash',
                          ],
                          if (b.failed > 0) '${b.failed} failed',
                          if (b.purged > 0) '${b.purged} deleted for good',
                        ].join(' · '),
                      ),
                      trailing: Wrap(
                        children: [
                          if (b.trashed > 0)
                            TextButton(
                              onPressed: busy ? null : () => empty(b),
                              child: const Text('Delete for good'),
                            ),
                          if (b.canUndo)
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => undoFiles(ref, b.id),
                              child: const Text('Undo'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
