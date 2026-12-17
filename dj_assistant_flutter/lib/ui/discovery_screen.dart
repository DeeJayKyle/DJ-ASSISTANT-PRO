import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/crates.dart';
import '../services/cloud/discovery.dart';
import '../services/cloud/online_metadata_service.dart';
import 'format.dart';
import 'playlist_links_panel.dart';
import 'state.dart';
import 'theme.dart';
import 'widgets.dart';

/// A seed ("Artist - Title") handed to Discovery, e.g. by the Assistant.
class DiscoverySeedNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? v) => state = v;
}

final discoverySeedProvider = NotifierProvider<DiscoverySeedNotifier, String?>(
  DiscoverySeedNotifier.new,
);

/// Analysis → Discovery: import a tracklist (Spotify CSV, YouTube playlist
/// titles, any CSV or pasted "Artist - Title" lines) and see which songs
/// you already have, verified by Gemini; or find tracks like a seed.
class DiscoveryScreen extends ConsumerStatefulWidget {
  const DiscoveryScreen({super.key});
  @override
  ConsumerState<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends ConsumerState<DiscoveryScreen> {
  final _list = TextEditingController();
  final _seed = TextEditingController();
  List<DiscoveryMatch>? _matches;
  List<(String, String, int?, double, String)>? _similar;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(discoverySeedProvider);
    if (s != null && s.isNotEmpty) {
      _seed.text = s;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(discoverySeedProvider.notifier).set(null);
        _findSimilar();
      });
    }
  }

  @override
  void dispose() {
    _list.dispose();
    _seed.dispose();
    super.dispose();
  }

  Future<void> _import() async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Tracklists', extensions: ['csv', 'txt', 'm3u']),
      ],
    );
    if (f == null) return;
    _list.text = await File(f.path).readAsString();
    setState(() {});
  }

  Future<void> _match() async {
    final s = ref.read(sessionProvider);
    final lines = parseTracklist(_list.text);
    if (lines.isEmpty) {
      toast('No "Artist - Title" lines or artist/title columns found.');
      return;
    }
    setState(() => _busy = true);
    final r = await guard(() => matchTracklist(s.cat, lines, gemini: s.gemini));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _matches = r;
    });
  }

  Future<void> _findSimilar() async {
    final s = ref.read(sessionProvider);
    final lines = parseTracklist(_seed.text);
    if (lines.isEmpty) {
      toast('Type the seed as "Artist - Title".');
      return;
    }
    final have = localCandidates(
      s.cat,
      lines.first,
    ).where((c) => c.$3).firstOrNull;
    if (have == null) {
      toast("That track isn't in your library.");
      return;
    }
    setState(() => _busy = true);
    final r = await guard(
      () => similarTo(
        s.cat,
        have.$1,
        lastfm: OnlineMetadataService.forCatalogue(s.cat, s.online, s.secrets),
      ),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _similar = r;
    });
  }

  Future<void> _toCrate(List<int> ids) async {
    if (ids.isEmpty) return;
    final name = await askText(
      context,
      title: 'New crate',
      label: 'Crate name',
      ok: 'Create',
    );
    if (name == null) return;
    final s = ref.read(sessionProvider);
    await guard(
      () {
        final c = s.crates.create(CrateInput(name: name, kind: 'manual'));
        s.crates.addTracks(c.id, ids);
      },
      done: 'Made "$name" with ${plural(ids.length, 'track')}.',
      bump: ref,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = DjTokens.of(context);
    final s = ref.watch(sessionProvider);
    final gemini = s.gemini != null;
    final m = _matches;
    final have = m?.where((x) => x.trackId != null).toList() ?? const [];
    return PageFrame(
      title: 'Discovery',
      subtitle:
          'Which songs of a playlist you already have, and tracks that sound '
          'like one you love.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PlaylistLinksPanel(),
          const SizedBox(height: Space.x3),
          Panel(
            title: 'Match a tracklist',
            subtitle: gemini
                ? 'Close matches are checked by Gemini, which tells versions apart.'
                : 'Exact matches only. Turn on Gemini on the Analyse page to check close ones.',
            trailing: OutlinedButton.icon(
              onPressed: _busy ? null : _import,
              icon: const Icon(Icons.file_open_outlined, size: 18),
              label: const Text('Import CSV or text…'),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _list,
                  minLines: 4,
                  maxLines: 10,
                  decoration: const InputDecoration(
                    hintText:
                        'Paste a Spotify or YouTube playlist, a CSV, or one '
                        '"Artist - Title" per line',
                  ),
                ),
                const SizedBox(height: Space.x3),
                Wrap(
                  spacing: Space.x3,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _match,
                      icon: const Icon(Icons.manage_search),
                      label: const Text('Find in my library'),
                    ),
                    if (have.isNotEmpty)
                      OutlinedButton.icon(
                        onPressed: () =>
                            _toCrate([for (final x in have) x.trackId!]),
                        icon: const Icon(Icons.playlist_add, size: 18),
                        label: Text(
                          'Crate of the ${plural(have.length, 'match', 'matches')}',
                        ),
                      ),
                  ],
                ),
                if (_busy) ...[
                  const SizedBox(height: Space.x3),
                  const LinearProgressIndicator(),
                ],
                if (m != null) ...[
                  const SizedBox(height: Space.x3),
                  Text(
                    'You have ${have.length} of ${m.length}.',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  for (final x in m)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        x.trackId != null
                            ? Icons.check_circle_outline
                            : Icons.remove_circle_outline,
                        color: x.trackId != null ? t.ok : t.faint,
                      ),
                      title: Text('${x.line.artist} – ${x.line.title}'),
                      subtitle: Text(switch (x.via) {
                        'exact' => 'In your library',
                        'gemini' =>
                          'In your library (Gemini, ${x.confidence}%)',
                        _ => 'Not in your library',
                      }),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: Space.x3),
          Panel(
            title: 'Tracks like this one',
            subtitle:
                'Sound-alikes from your library (Gemini Embedding vectors) and '
                'similar tracks from Last.fm, when those are on.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _seed,
                        decoration: const InputDecoration(
                          labelText: 'Seed track (Artist - Title)',
                        ),
                        onSubmitted: (_) => _findSimilar(),
                      ),
                    ),
                    const SizedBox(width: Space.x3),
                    FilledButton(
                      onPressed: _busy ? null : _findSimilar,
                      child: const Text('Discover'),
                    ),
                  ],
                ),
                if (_similar != null) ...[
                  const SizedBox(height: Space.x3),
                  if (_similar!.isEmpty)
                    const HintText(
                      'Nothing yet: run Analyse with sound-alike vectors on, '
                      'or turn on Last.fm.',
                    ),
                  for (final (a, ti, id, score, src) in _similar!)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        id != null
                            ? Icons.library_music_outlined
                            : Icons.public,
                        color: id != null ? t.accent : t.faint,
                      ),
                      title: Text('$a – $ti'),
                      subtitle: Text(
                        '$src · ${(score * 100).round()}%'
                        '${id == null ? ' · not in your library' : ''}',
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
