import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/cloud_cache.dart';
import '../services/cloud/cloud_crew.dart';
import '../services/cloud/gemini_cloud_service.dart';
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

/// One opt-in metadata service as the page lists it.
class _Provider {
  const _Provider(this.id, this.name, this.gives, {this.key});
  final String id, name, gives;

  /// What its key is called, when it needs one.
  final String? key;
}

const _providers = [
  _Provider(
    'musicbrainz',
    'MusicBrainz',
    'Recording, release, label and original year. Free.',
  ),
  _Provider(
    'deezer',
    'Deezer',
    'Album, release date, label, genre and sometimes BPM. Free, no key.',
  ),
  _Provider(
    'itunes',
    'Apple iTunes',
    'Official title and artist spelling, album, year, genre and cover art. '
        'Free, no key (about 20 lookups a minute, so asked only when needed).',
  ),
  _Provider(
    'discogs',
    'Discogs',
    'Release, year, label and detailed styles (Deep House, Afro House…) '
        'plus cover art. Free personal token.',
    key: 'Discogs personal access token (discogs.com → Settings → Developers)',
  ),
  _Provider(
    'getsongbpm',
    'GetSongBPM',
    'BPM and musical / Camelot key. Free key.',
    key: 'GetSongBPM API key',
  ),
  _Provider(
    'lastfm',
    'Last.fm',
    'Genre and mood tags, similar tracks for Discovery. Free key.',
    key: 'Last.fm API key',
  ),
];

/// Analysis → Analyse: the Cloud Analysis crew. Four stages (Scout,
/// Librarian, Gemini Brain, Clerk) with live progress, pause and stop;
/// Gemini and every metadata service are opt-in here.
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

  void _run() {
    final s = ref.read(sessionProvider);
    final target = ref.read(analyseTargetProvider);
    guard(
      () => s.runAnalyse(scope: scope, ids: scope == 'ids' ? target?.$2 : null),
      done: 'The crew is on it…',
    );
    setState(() {});
  }

  Future<void> _setKey(String id, String name, String label) async {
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
        s.settings.setService(id, true);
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
          '$geminiFlashModel hears a 25-second snippet of each track and '
          'judges the metadata; $geminiEmbeddingModel makes sound-alike '
          'vectors. Your own API key, kept in Windows Credential Manager.',
      child: Column(
        children: [
          row(
            icon: Icons.auto_awesome_outlined,
            name: 'Gemini analysis',
            gives: services['gemini']?['has_key'] == true
                ? 'BPM, key, energy, genre, mood, cue points and clean tags.'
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
              'computer by ffmpeg, then deleted), the file and folder name, '
              'the current tags and what the services below found. Analyses '
              'are cached by the audio\'s fingerprint (SHA-256), so a track '
              'is never sent twice. ${plural(s.cloudCache.size, 'track')} cached, '
              '${plural(s.embeddings.count, 'vector')} stored.',
            ),
          ),
        ],
      ),
    );

    final providers = Panel(
      title: 'Metadata services',
      subtitle:
          'Ground truth for the Judge, asked while Gemini listens, each at '
          'its own fair-use speed. MusicBrainz and GetSongBPM are asked only '
          'when the others leave something open, and answers are remembered '
          'between runs. Only artist and title are sent.',
      child: Column(
        children: [
          for (final a in _providers)
            row(
              icon: Icons.public,
              name: a.name,
              gives: a.gives,
              on: services[a.id]?['enabled'] == true,
              extra: a.key == null
                  ? null
                  : TextButton(
                      onPressed: () => _setKey(a.id, a.name, a.key!),
                      child: Text(
                        services[a.id]?['has_key'] == true
                            ? 'Change key'
                            : 'Add key',
                      ),
                    ),
              onChanged: live
                  ? null
                  : (v) {
                      if (v &&
                          a.key != null &&
                          services[a.id]?['has_key'] != true) {
                        _setKey(a.id, a.name, a.key!);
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
              ApplyMode.confident =>
                'Apply confident fixes: empty fields and fixes the Judge is at least '
                    '${(confidentFix * 100).round()}% sure of are written at once. Undo is under Changes.',
            }),
          ),
        ],
      ),
    );

    return PageFrame(
      title: 'Analyse',
      subtitle:
          'The Cloud Analysis crew: Gemini hears each track and judges its '
          'tags against MusicBrainz, Deezer, GetSongBPM and Last.fm. '
          'Findings go to Changes.',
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
