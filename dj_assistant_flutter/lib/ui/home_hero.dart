import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/cloud/tag_race.dart';
import '../services/files/file_tools.dart';
import 'format.dart';
import 'hubs.dart';
import 'library_screen.dart' show addMusicFolders;
import 'state.dart';
import 'theme.dart';
import 'widgets.dart';

/// Home's banner: what the library is, and the two things to do most often.
class HomeHero extends ConsumerWidget {
  const HomeHero({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DjTokens.of(context);
    final text = Theme.of(context).textTheme;
    final n = ref.watch(statsProvider)['tracks'] ?? 0;
    final nav = ref.read(viewProvider.notifier);
    const shape = WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(borderRadius: Radii.medium),
    );
    return Container(
      padding: const EdgeInsets.all(Space.x6),
      decoration: BoxDecoration(gradient: t.sweep, borderRadius: Radii.large),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.x6,
        runSpacing: Space.x4,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Your crate, sorted.',
                style: text.displaySmall?.copyWith(color: Colors.white),
              ),
              const SizedBox(height: Space.x1),
              Text(
                n == 0
                    ? 'Bring in your music, tag it, and send it to Serato.'
                    : '${plural(n, 'track')} ready. Bring in new music, or tidy what you have.',
                style: text.bodyLarge?.copyWith(color: Colors.white),
              ),
            ],
          ),
          Wrap(
            spacing: Space.x3,
            runSpacing: Space.x2,
            children: [
              FilledButton.icon(
                style: const ButtonStyle(
                  backgroundColor: WidgetStatePropertyAll(Colors.white),
                  foregroundColor: WidgetStatePropertyAll(Color(0xFF1B1D25)),
                  shape: shape,
                ),
                onPressed: () => nav.go('import'),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Import music'),
              ),
              OutlinedButton.icon(
                style: const ButtonStyle(
                  foregroundColor: WidgetStatePropertyAll(Colors.white),
                  side: WidgetStatePropertyAll(
                    BorderSide(color: Colors.white70),
                  ),
                  shape: shape,
                ),
                onPressed: () => nav.go('analyse'),
                icon: const Icon(Icons.auto_fix_high, color: Colors.white),
                label: const Text('Tag my library'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The first steps, each ticked off when done. Gone once all are, or when
/// the DJ hides it.
class SetupChecklist extends ConsumerWidget {
  const SetupChecklist({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(versionProvider);
    final s = ref.watch(sessionProvider);
    final t = DjTokens.of(context);
    if (uiPref(s, 'setup_hidden') == true) return const SizedBox.shrink();
    final nav = ref.read(viewProvider.notifier);
    final services = {for (final x in s.settings.services()) x['id']: x};
    final hasKey = services['gemini']?['has_key'] == true;
    final off = [
      for (final a in tagSources)
        if (services[a.id]?['enabled'] != true && (a.key == null || hasKey)) a,
    ];
    final steps = <(bool, String, String, String, VoidCallback)>[
      (
        ref.watch(rootsProvider).isNotEmpty,
        'Choose your library folder',
        'The folder your music lives in.',
        'Add folder',
        () => addMusicFolders(ref),
      ),
      (
        hasKey,
        'Add a Gemini API key',
        'Free from Google. Needed for Google Search, messy file names, energy and mood.',
        'Add key',
        () => nav.go('analyse'),
      ),
      (
        off.isEmpty && hasKey,
        'Turn on your tag sources',
        'Google Search and YouTube fix genre, year, artist and title. Artist and title are sent to them (and the file name to Google when it searches harder).',
        'Turn on',
        () => guard(
          () {
            for (final a in off) {
              s.settings.setService(a.id, true);
            }
          },
          done: hasKey
              ? 'Tag sources are on.'
              : 'YouTube is on. Google Search needs your Gemini key.',
          bump: ref,
        ),
      ),
      (
        s.seratoDirs.isNotEmpty,
        'Find your Serato folder',
        'So crates and tags reach Serato.',
        'Choose',
        () => nav.go('settings'),
      ),
    ];
    final left = steps.where((x) => !x.$1).length;
    if (left == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Space.x4),
      child: Panel(
        title: 'Finish setting up',
        subtitle: '${steps.length - left} of ${steps.length} done',
        trailing: TextButton(
          onPressed: () {
            setUiPref(s, 'setup_hidden', true);
            ref.read(versionProvider.notifier).bump();
          },
          child: const Text('Hide'),
        ),
        child: Column(
          children: [
            for (final (done, title, why, go, act) in steps)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  done ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: done ? t.ok : t.faint,
                  semanticLabel: done ? 'Done' : 'To do',
                ),
                title: Text(title),
                subtitle: done ? null : Text(why),
                trailing: done
                    ? null
                    : OutlinedButton(onPressed: act, child: Text(go)),
              ),
          ],
        ),
      ),
    );
  }
}

/// The file tools as cards.
class ToolCards extends ConsumerWidget {
  const ToolCards({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DjTokens.of(context);
    final text = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 860 ? 3 : (box.maxWidth >= 520 ? 2 : 1);
        final w = (box.maxWidth - Space.x3 * (cols - 1)) / cols;
        return Wrap(
          spacing: Space.x3,
          runSpacing: Space.x3,
          children: [
            for (final tool in FileTool.values)
              SizedBox(
                width: w,
                height: 112,
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => ref
                        .read(viewProvider.notifier)
                        .go(
                          tool == FileTool.duplicates ? 'duplicates' : tool.id,
                        ),
                    child: Padding(
                      padding: const EdgeInsets.all(Space.x4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(Space.x2),
                            decoration: BoxDecoration(
                              gradient: t.sweep,
                              borderRadius: Radii.medium,
                            ),
                            child: Icon(
                              tool == FileTool.duplicates
                                  ? Icons.content_copy_outlined
                                  : tabOf(tool.id)!.icon,
                              size: IconSizes.lg,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: Space.x3),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(tool.title, style: text.titleSmall),
                                const SizedBox(height: 2),
                                Expanded(
                                  child: Text(
                                    tool.what,
                                    style: text.bodySmall,
                                    overflow: TextOverflow.fade,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
