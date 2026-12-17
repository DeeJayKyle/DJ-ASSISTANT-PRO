import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/cloud/playlists.dart';
import 'format.dart';
import 'state.dart';
import 'theme.dart';
import 'widgets.dart';

/// Discovery → Playlist links: paste a Spotify playlist or album link, or a
/// YouTube / YouTube Music playlist link, and get a crate (and a Serato
/// crate) of the songs you own. Missing songs come with store links; once
/// bought and in the library, they join the crates by themselves.
class PlaylistLinksPanel extends ConsumerStatefulWidget {
  const PlaylistLinksPanel({super.key});
  @override
  ConsumerState<PlaylistLinksPanel> createState() => _PlaylistLinksPanelState();
}

class _PlaylistLinksPanelState extends ConsumerState<PlaylistLinksPanel> {
  final _link = TextEditingController();
  PlaylistSync? _last;
  bool _busy = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _setKey(String id, String name, String label) async {
    final s = ref.read(sessionProvider);
    final v = await askText(
      context,
      title: name,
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

  Future<void> _import() async {
    final s = ref.read(sessionProvider);
    final link = _link.text.trim();
    if (parsePlaylistLink(link) == null) {
      toast(
        'Paste a Spotify playlist or album link, or a YouTube / YouTube '
        'Music playlist link.',
        error: true,
      );
      return;
    }
    setState(() => _busy = true);
    final r = await guard(() => s.importPlaylist(link), bump: ref);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r != null) {
        _last = r;
        _link.clear();
        toast(r.summary);
      }
    });
  }

  Future<void> _refresh() async {
    final s = ref.read(sessionProvider);
    setState(() => _busy = true);
    final r = await guard(
      () => s.playlists.refreshAll(s.online, s.secrets, gemini: s.gemini),
      bump: ref,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (r != null) {
      final (done, errors) = r;
      toast(
        [
          'Checked ${plural(done.length, 'playlist')}',
          ...errors.take(2),
        ].join(' · '),
        error: errors.isNotEmpty,
      );
    }
  }

  Future<void> _missing(int id) async {
    final s = ref.read(sessionProvider);
    setState(() => _busy = true);
    final r = await guard(() => s.playlists.rematch(id), bump: ref);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (r != null) _last = r;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = DjTokens.of(context);
    final s = ref.watch(sessionProvider);
    ref.watch(versionProvider);
    final services = {for (final x in s.settings.services()) '${x['id']}': x};
    bool ready(String id) =>
        services[id]?['enabled'] == true && services[id]?['has_key'] == true;
    final saved = s.playlists.list();
    final last = _last;

    Widget keyChip(String id, String name, String label) => ActionChip(
      avatar: Icon(
        ready(id) ? Icons.check_circle_outline : Icons.key_outlined,
        size: 18,
        color: ready(id) ? t.ok : t.faint,
      ),
      label: Text(ready(id) ? '$name ready' : 'Add $name key'),
      onPressed: () => _setKey(id, name, label),
    );

    return Panel(
      title: 'Playlist links → crates',
      subtitle:
          'Paste a Spotify playlist or album, a YouTube / YouTube Music '
          'playlist, or a YouTube DJ mix (its timestamped tracklist is read '
          'from the description or comments). You get a crate of the songs you own, in DJ Assistant and '
          'in Serato (under “Playlists”), and store links for the rest. Bought '
          'songs join the crates by themselves after the next scan.',
      trailing: saved.isEmpty
          ? null
          : OutlinedButton.icon(
              onPressed: _busy ? null : _refresh,
              icon: const Icon(Icons.sync, size: 18),
              label: const Text('Check all now'),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: Space.x2,
            runSpacing: Space.x2,
            children: [
              keyChip(
                'spotify',
                'Spotify',
                'Client ID:Client secret (developer.spotify.com → your app)',
              ),
              keyChip(
                'youtube',
                'YouTube',
                'YouTube Data API v3 key (console.cloud.google.com)',
              ),
            ],
          ),
          const SizedBox(height: Space.x3),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _link,
                  decoration: const InputDecoration(
                    labelText: 'Playlist, album or DJ-mix link',
                    hintText:
                        'https://open.spotify.com/playlist/…, '
                        'https://music.youtube.com/playlist?list=… or a '
                        'YouTube mix with a tracklist (youtube.com/watch?v=…)',
                  ),
                  onSubmitted: (_) => _import(),
                ),
              ),
              const SizedBox(width: Space.x3),
              FilledButton.icon(
                onPressed: _busy ? null : _import,
                icon: const Icon(Icons.playlist_add),
                label: const Text('Make crates'),
              ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: Space.x3),
            const LinearProgressIndicator(),
          ],
          const SizedBox(height: Space.x2),
          const HintText(
            'Only the song list is read. DJ Assistant never downloads audio '
            'from Spotify or YouTube; buy missing songs from a store and they '
            'are added here automatically.',
            icon: Icons.info_outline,
          ),
          for (final r in saved)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                r.source == 'spotify'
                    ? Icons.queue_music
                    : Icons.smart_display_outlined,
                color: t.accent,
              ),
              title: Text(r.name),
              subtitle: Text(
                '${r.matched} in your library · ${r.missing} missing'
                '${r.seratoCrate == null ? '' : ' · Serato: ${r.seratoCrate!.replaceAll('%%', ' › ')}'}',
              ),
              trailing: Wrap(
                spacing: Space.x1,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Tooltip(
                    message: 'Keep this crate up to date by itself',
                    child: Switch(
                      value: r.autoRefresh,
                      onChanged: (v) => guard(
                        () => s.playlists.setAutoRefresh(r.id, v),
                        bump: ref,
                      ),
                    ),
                  ),
                  if (r.missing > 0)
                    TextButton(
                      onPressed: _busy ? null : () => _missing(r.id),
                      child: const Text('Missing songs'),
                    ),
                  IconButton(
                    tooltip: 'Forget this link (its crates stay)',
                    icon: const Icon(Icons.link_off, size: 18),
                    onPressed: () =>
                        guard(() => s.playlists.forget(r.id), bump: ref),
                  ),
                ],
              ),
            ),
          if (last != null && last.missing.isNotEmpty) ...[
            const SizedBox(height: Space.x3),
            Text(
              'Missing from “${last.name}”',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            for (final l in last.missing.take(200))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.remove_circle_outline, color: t.faint),
                title: Text('${l.artist} – ${l.title}'),
                subtitle: Wrap(
                  spacing: Space.x2,
                  children: [
                    for (final MapEntry(key: store, value: url)
                        in storeSearchLinks(l).entries)
                      InkWell(
                        onTap: () => openUrl(url),
                        child: Text(
                          store,
                          style: TextStyle(
                            color: t.accent,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
