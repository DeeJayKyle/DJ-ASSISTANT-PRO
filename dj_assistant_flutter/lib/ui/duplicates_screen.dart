import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/embeddings.dart';
import '../core/name_duplicates.dart';
import '../services/cloud/discovery.dart';
import 'format.dart';
import 'state.dart';
import 'theme.dart';
import 'widgets.dart';

/// Analysis → Duplicates: tracks that sound the same (Gemini Embedding
/// vectors, cosine ≥ 0.96), and tracks that fit a crate. Searched in
/// memory on this computer; nothing is sent anywhere and nothing is deleted.
class DuplicatesScreen extends ConsumerStatefulWidget {
  const DuplicatesScreen({super.key});
  @override
  ConsumerState<DuplicatesScreen> createState() => _DuplicatesScreenState();
}

class _DuplicatesScreenState extends ConsumerState<DuplicatesScreen> {
  List<DuplicatePair>? _pairs;
  List<NameDuplicateGroup>? _named;
  bool _naming = false;

  Future<void> _findNamed() async {
    final input = nameDuplicateInput(ref.read(sessionProvider).cat);
    setState(() => _naming = true);
    try {
      final g = await findNameDuplicatesInBackground(input);
      if (mounted) setState(() => _named = g);
    } finally {
      if (mounted) setState(() => _naming = false);
    }
  }

  /// "MP3 · 320 kbps · Music/House/…" for one file of a group.
  String _file(int id) {
    final r = ref.read(sessionProvider).cat.db.select(
      'SELECT path, format, bitrate_kbps, lossless FROM tracks WHERE id=?',
      [id],
    );
    if (r.isEmpty) return '';
    final x = r.first;
    return [
      x['format'] ?? '',
      if (x['lossless'] == 1)
        'lossless'
      else if (x['bitrate_kbps'] != null)
        '${x['bitrate_kbps']} kbps',
      x['path'],
    ].where((v) => '$v'.isNotEmpty).join(' · ');
  }

  int? _crate;
  List<(int, double)>? _fits;

  String _name(int id) {
    final r = ref.read(sessionProvider).cat.db.select(
      'SELECT COALESCE(u.artist, t.artist) AS a, COALESCE(u.title, t.title) AS ti, '
      't.file_name FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
      [id],
    );
    if (r.isEmpty) return '#$id';
    final x = r.first;
    return x['a'] != null && x['ti'] != null
        ? '${x['a']} – ${x['ti']}'
        : '${x['file_name']}';
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider);
    ref.watch(versionProvider);
    final t = DjTokens.of(context);
    final vectors = s.embeddings.count;
    final crates = s.crates.list();
    return PageFrame(
      title: 'Duplicates',
      subtitle:
          'Tracks that sound the same, even with different names, tags or '
          'formats, and tracks that fit a crate. Nothing is deleted.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (vectors < 2)
            const Panel(
              child: HintText(
                'No sound-alike vectors yet. Turn on Gemini and "Sound-alike '
                'vectors" on the Analyse page, then run Analyse.',
              ),
            ),
          Panel(
            title: 'Same song, saved twice (by name)',
            subtitle:
                'Artist and title compared after removing "feat." credits '
                'and putting co-artists in order, then near matches '
                '(${(nameDuplicateSimilarity * 100).round()}% alike) for '
                'typos. A remix, edit or extended mix is never matched with '
                'the original. Works offline.',
            trailing: FilledButton.icon(
              onPressed: _naming ? null : _findNamed,
              icon: const Icon(Icons.text_fields, size: 18),
              label: Text(_naming ? 'Looking…' : 'Find by name'),
            ),
            child: _named == null
                ? const SizedBox.shrink()
                : _named!.isEmpty
                ? const HintText('No songs saved twice under similar names.')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      HintText(
                        '${plural(_named!.length, 'song')} with more than one '
                        'file. Nothing is deleted; compare and remove copies '
                        'yourself.',
                      ),
                      for (final g in _named!.take(500))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Text(
                            g.fuzzy ? 'similar' : 'same',
                            style: TextStyle(color: t.accent),
                          ),
                          title: Text(_name(g.ids.first)),
                          subtitle: Text(
                            [for (final id in g.ids) _file(id)].join('\n'),
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: Space.x3),
          Panel(
            title: 'Acoustic duplicates',
            subtitle:
                '${plural(vectors, 'track')} with a vector. Pairs at least '
                '${(duplicateThreshold * 100).round()}% alike.',
            trailing: FilledButton.icon(
              onPressed: vectors < 2
                  ? null
                  : () => setState(() => _pairs = s.embeddings.duplicates()),
              icon: const Icon(Icons.content_copy_outlined, size: 18),
              label: const Text('Find duplicates'),
            ),
            child: _pairs == null
                ? const SizedBox.shrink()
                : _pairs!.isEmpty
                ? const HintText('No duplicates found.')
                : Column(
                    children: [
                      for (final d in _pairs!.take(500))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Text(
                            '${(d.similarity * 100).toStringAsFixed(1)}%',
                            style: TextStyle(color: t.accent),
                          ),
                          title: Text(_name(d.a)),
                          subtitle: Text(_name(d.b)),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: Space.x3),
          Panel(
            title: 'Tracks that fit this crate',
            subtitle:
                'Library tracks that sound most like the crate as a whole.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: _crate,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Crate'),
                  items: [
                    for (final c in crates)
                      DropdownMenuItem(value: c.id, child: Text(c.name)),
                  ],
                  onChanged: (v) => setState(() {
                    _crate = v;
                    _fits = v == null ? null : tracksThatFit(s.cat, v);
                  }),
                ),
                if (_fits != null) ...[
                  const SizedBox(height: Space.x3),
                  if (_fits!.isEmpty)
                    const HintText(
                      'None of this crate\'s tracks has a vector yet.',
                    ),
                  for (final (id, sim) in _fits!)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(_name(id)),
                      subtitle: Text('${(sim * 100).round()}% like the crate'),
                      trailing: TextButton(
                        onPressed: () => guard(
                          () => s.crates.addTracks(_crate!, [id]),
                          done: 'Added to the crate.',
                          bump: ref,
                        ),
                        child: const Text('Add'),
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
