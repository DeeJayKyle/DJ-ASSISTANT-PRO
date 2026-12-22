import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/cloud_cache.dart';
import '../online/online.dart' show serviceInfo;
import '../services/cloud/cloud_crew.dart';
import '../services/cloud/gemini_cloud_service.dart';
import '../services/cloud/tag_race.dart';
import 'format.dart';
import 'state.dart';
import 'theme.dart';
import 'widgets.dart';

/// Tracks sent from the Library to Analyse (label, ids), or null.
class AnalyseTargetNotifier extends Notifier<(String, List<int>)?> {
  @override
  (String, List<int>)? build() => null;
  void set((String, List<int>)? v) => state = v;
}

final analyseTargetProvider =
    NotifierProvider<AnalyseTargetNotifier, (String, List<int>)?>(
      AnalyseTargetNotifier.new,
    );

/// Runs the crew on [ids] straight away (from the Library) and opens the page.
Future<void> startOnlineAnalysis(WidgetRef ref, List<int> ids) async {
  if (ids.isEmpty) return;
  final s = ref.read(sessionProvider);
  ref.read(analyseTargetProvider.notifier).set((
    '${plural(ids.length, 'selected track')} from the Library',
    ids,
  ));
  await guard(
    () => s.runAnalyse(scope: 'ids', ids: ids),
    done: 'Analysing ${plural(ids.length, 'track')}…',
  );
  ref.read(viewProvider.notifier).go('analyse');
}

/// Analysis → Analyse: the Cloud Analysis crew. Four stages (Scout,
/// Tag race, Gemini Brain, Clerk) with live progress, pause and stop;
/// Gemini and every tag source are opt-in here.
class AnalyseScreen extends ConsumerStatefulWidget {
  const AnalyseScreen({super.key});
  @override
  ConsumerState<AnalyseScreen> createState() => _AnalyseScreenState();
}

class _AnalyseScreenState extends ConsumerState<AnalyseScreen> {
  String scope = 'new';
  Timer? _tick;
  String? _was;

  @override
  void initState() {
    super.initState();
    if (ref.read(analyseTargetProvider) != null) scope = 'ids';
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      final st = ref.read(sessionProvider).jobs.status('online').state;
      if (st == 'running' || st == 'paused' || st != _was) {
        if (_was != null && st != _was) {
          ref.read(versionProvider.notifier).bump();
        }
        _was = st;
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _run() async {
    final s = ref.read(sessionProvider);
    final ids = scope == 'ids' ? ref.read(analyseTargetProvider)?.$2 : null;
    // the first look at a whole library can be thousands of searches: say so
    if (scope != 'ids') {
      final e = estimateRace(s.cat, s.secrets, scope, ids);
      final asked = s.cat.getSetting(wholeLibraryOk) == '1';
      if (e.tracks > 0 && (!asked || scope == 'all')) {
        final go = await confirm(
          context,
          title: 'Look up ${plural(e.tracks, 'track')}?',
          message:
              'All your tag sources are asked about each track. Genre and '
              'year are replaced, and sure spelling corrections are made to '
              'artist and title; every change is listed under Changes and '
              'can be undone.'
              '${e.googleSearches > 0 ? '\n\nThis takes about ${plural(e.googleSearches, 'Google lookup')} on your Gemini API key, and a second, thorough one for each song that still has a tag missing. Google may charge for searches beyond the free ones; see your quota in Google AI Studio.' : ''}'
              '\n\nYou can pause or stop at any time and carry on later.',
          ok: 'Start',
        );
        if (!go) return;
      }
      if (e.tracks > 0) s.cat.setSetting(wholeLibraryOk, '1');
    }
    await guard(
      () => s.runAnalyse(scope: scope, ids: ids),
      done: 'The crew is on it…',
    );
    if (mounted) setState(() {});
  }

  Future<void> _setKey(
    String id,
    String name,
    String label, {
    String? turnOn,
  }) async {
    final s = ref.read(sessionProvider);
    final v = await askText(
      context,
      title: '$name key',
      label: label,
      ok: 'Save',
      obscure: true,
    );
    if (v == null) return;
    await guard(
      () {
        s.settings.setSecret(id, v);
        s.settings.setService(turnOn ?? id, true);
      },
      done: '$name is on. The key is kept in Windows Credential Manager.',
      bump: ref,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider);
    ref.watch(versionProvider);
    final t = DjTokens.of(context);
    final text = Theme.of(context).textTheme;
    final job = s.jobs.status('online');
    final live = job.state == 'running' || job.state == 'paused';
    final paused = job.state == 'paused';
    final report = lastAnalyseReport(s.cat);
    final target = ref.watch(analyseTargetProvider);
    final services = {for (final x in s.settings.services()) '${x['id']}': x};
    final settings = s.settings.all();
    final geminiOn =
        services['gemini']?['enabled'] == true &&
        services['gemini']?['has_key'] == true;
    final mode = ApplyMode.values.firstWhere(
      (m) => m.id == settings['cloud_apply_mode'],
      orElse: () => ApplyMode.review,
    );

    final controls = Panel(
      child: Wrap(
        spacing: Space.x3,
        runSpacing: Space.x3,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 340,
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: scope,
              decoration: const InputDecoration(labelText: 'Work on'),
              items: [
                DropdownMenuItem(
                  value: 'new',
                  child: Text(analyseScopes['new']!),
                ),
                DropdownMenuItem(
                  value: 'all',
                  child: Text(analyseScopes['all']!),
                ),
                if (target != null)
                  DropdownMenuItem(value: 'ids', child: Text(target.$1)),
              ],
              onChanged: live
                  ? null
                  : (v) => setState(() => scope = v ?? 'new'),
            ),
          ),
          SizedBox(
            width: 260,
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: mode.id,
              decoration: const InputDecoration(labelText: 'Findings'),
              items: [
                for (final m in ApplyMode.values)
                  DropdownMenuItem(value: m.id, child: Text(m.label)),
              ],
              onChanged: live
                  ? null
                  : (v) => guard(
                      () => s.settings.set('cloud_apply_mode', v),
                      bump: ref,
                    ),
            ),
          ),
          FilledButton.icon(
            onPressed: live ? null : _run,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.x5,
                vertical: Space.x4,
              ),
            ),
            icon: const Icon(Icons.cloud_sync_outlined),
            label: const Text('Analyse'),
          ),
          Tooltip(
            message: 'Adds the release cover to every song whose file has no picture. A picture already in a file is never replaced.',
            child: OutlinedButton.icon(
              onPressed: live || s.jobs.running('cover_art')
                  ? null
                  : () => guard(
                      s.startCoverArt,
                      done: 'Looking for missing cover art in the background…',
                      bump: ref,
                    ),
              icon: const Icon(Icons.image_outlined),
              label: const Text('Add missing cover art'),
            ),
          ),
          Tooltip(
            message: 'Finds files sold as 320 kbps or lossless that were made from a smaller MP3. Files are only read; findings appear under Health.',
            child: OutlinedButton.icon(
              onPressed: s.jobs.running('transcode_check')
                  ? null
                  : () => guard(
                      s.startTranscodeCheck,
                      done: 'Checking for fake bitrates in the background…',
                      bump: ref,
                    ),
              icon: const Icon(Icons.graphic_eq),
              label: const Text('Check for fake bitrates'),
            ),
          ),
          if (live) ...[
            OutlinedButton.icon(
              onPressed: () => s.jobs.pause('online', !paused),
              icon: Icon(paused ? Icons.play_arrow : Icons.pause),
              label: Text(paused ? 'Resume' : 'Pause'),
            ),
            OutlinedButton.icon(
              onPressed: () => s.jobs.cancel('online'),
              icon: const Icon(Icons.stop),
              label: const Text('Stop'),
            ),
          ],
        ],
      ),
    );

    final stage = live ? (crewStageOf(job.message) ?? 1) : 0;
    final crew = Panel(
      title: 'Cloud Analysis crew',
      subtitle: live
          ? (paused ? 'Paused' : (job.message ?? 'Working…'))
          : 'Four stages, one after the other. Pause or stop at any time.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (name, what)) in crewStages.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.x2),
              child: Row(
                children: [
                  Icon(
                    stage > i + 1
                        ? Icons.check_circle
                        : stage == i + 1
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: stage >= i + 1 ? t.accent : t.faint,
                    size: IconSizes.md,
                  ),
                  const SizedBox(width: Space.x3),
                  SizedBox(
                    width: 120,
                    child: Text(
                      '${i + 1}. $name',
                      style: text.labelLarge?.copyWith(
                        fontWeight: stage == i + 1
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  Expanded(
                    child: stage == i + 1
                        ? LinearProgressIndicator(
                            value: job.total > 0 ? job.done / job.total : null,
                          )
                        : Text(
                            what,
                            style: TextStyle(
                              color: t.faint,
                              fontSize: DjType.small,
                            ),
                          ),
                  ),
                  if (stage == i + 1 && job.total > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: Space.x3),
                      child: Text(
                        '${job.done} of ${job.total}',
                        style: TextStyle(
                          color: t.faint,
                          fontSize: DjType.small,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );

    final last = live || report == null
        ? null
        : Panel(
            child: Row(
              children: [
                Icon(Icons.flag_outlined, color: t.accent),
                const SizedBox(width: Space.x3),
                Expanded(
                  child: Text('${report['summary']}', style: text.bodyMedium),
                ),
                Text(
                  fmtDateTime(report['finished_at'] as int?),
                  style: TextStyle(color: t.faint, fontSize: DjType.small),
                ),
              ],
            ),
          );

    Widget row({
      required IconData icon,
      required String name,
      required String gives,
      required bool on,
      ValueChanged<bool>? onChanged,
      Widget? extra,
    }) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: on ? t.accent : t.faint),
      title: Text(name),
      subtitle: Text(gives),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?extra,
          Switch(value: on, onChanged: onChanged),
        ],
      ),
    );

    final gemini = Panel(
      title: 'Google Gemini',
      subtitle:
          '$geminiFlashModel hears a 25-second snippet of each track; '
          '$geminiEmbeddingModel makes sound-alike vectors. Your own API '
          'key, kept in Windows Credential Manager.',
      child: Column(
        children: [
          row(
            icon: Icons.auto_awesome_outlined,
            name: 'Gemini analysis',
            gives: services['gemini']?['has_key'] == true
                ? 'Energy, mood and cue points. BPM and key come from Serato.'
                : 'Add your Gemini API key (aistudio.google.com → Get API key).',
            on: geminiOn,
            extra: TextButton(
              onPressed: () =>
                  _setKey('gemini', 'Gemini', 'Gemini API key (AIza…)'),
              child: Text(
                services['gemini']?['has_key'] == true
                    ? 'Change key'
                    : 'Add key',
              ),
            ),
            onChanged: live
                ? null
                : (v) {
                    if (v && services['gemini']?['has_key'] != true) {
                      _setKey('gemini', 'Gemini', 'Gemini API key (AIza…)');
                      return;
                    }
                    guard(() => s.settings.setService('gemini', v), bump: ref);
                  },
          ),
          row(
            icon: Icons.hub_outlined,
            name: 'Sound-alike vectors',
            gives:
                'For Duplicates and "tracks that fit this crate". One extra '
                'request per track.',
            on: settings['cloud_embeddings'] == true,
            onChanged: live
                ? null
                : (v) => guard(
                    () => s.settings.set('cloud_embeddings', v),
                    bump: ref,
                  ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: Space.x2),
            child: HintText(
              'Sent to Google: a 25-second mono 64 kbps snippet (cut on this '
              'computer by ffmpeg, then deleted), the file name, artist, title '
              'and genre. Analyses are cached by the audio\'s fingerprint (SHA-256), so a track '
              'is never sent twice. ${plural(s.cloudCache.size, 'track')} cached, '
              '${plural(s.embeddings.count, 'vector')} stored.',
            ),
          ),
        ],
      ),
    );

    final totals = tagSourceTotals(s.cat);
    final geminiKey = services['gemini']?['has_key'] == true;
    String how(TagSource a) {
      final x = totals[a.id]!;
      if (x.answered == 0) return '';
      return '\nSo far: answered ${x.answered}, matched ${x.matched}, '
          'won ${x.won}, ${x.averageSeconds!.toStringAsFixed(1)} s on average.';
    }

    final providers = Panel(
      title: 'Tag sources',
      subtitle:
          'Every source that is on is asked about a track at the same time. '
          'The first to answer with both a genre and a year tags it. Only '
          'artist and title are sent.',
      child: Column(
        children: [
          for (final a in tagSources)
            row(
              icon: a == googleSource
                  ? Icons.search
                  : Icons.smart_display_outlined,
              name: serviceInfo(a.id)!.name,
              gives:
                  '${serviceInfo(a.id)!.gives}'
                  '${a.key != null && !geminiKey ? ' Needs your Gemini API key.' : ''}'
                  '${how(a)}',
              on:
                  services[a.id]?['enabled'] == true &&
                  (a.key == null || geminiKey),
              onChanged: live
                  ? null
                  : (v) {
                      if (v && a.key != null && !geminiKey) {
                        _setKey(
                          'gemini',
                          'Gemini',
                          'Gemini API key (AIza…)',
                          turnOn: a.id,
                        );
                        return;
                      }
                      guard(() => s.settings.setService(a.id, v), bump: ref);
                    },
            ),
          Padding(
            padding: const EdgeInsets.only(top: Space.x2),
            child: HintText(switch (mode) {
              ApplyMode.review => 'Review first: every finding waits under Changes until you accept it.',
              ApplyMode.fill => 'Fill empty fields: empty tags are filled at once; replacing a value waits under Changes.',
              ApplyMode.confident => 'Automatic: genre and year are replaced, empty albums are filled, and artist and title are corrected only when the match is sure. Everything can be undone under Changes.',
            }),
          ),
        ],
      ),
    );

    return PageFrame(
      title: 'Analyse',
      subtitle:
          'Your tag sources race to fill genre, year, artist and title; '
          'Gemini hears energy, mood and cues. Everything is listed under '
          'Changes.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          controls,
          const SizedBox(height: Space.x3),
          crew,
          if (last != null) ...[const SizedBox(height: Space.x3), last],
          const SizedBox(height: Space.x3),
          gemini,
          const SizedBox(height: Space.x3),
          providers,
        ],
      ),
    );
  }
}
