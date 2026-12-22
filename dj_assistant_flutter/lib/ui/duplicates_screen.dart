import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/embeddings.dart';
import '../services/cloud/discovery.dart';
import '../services/files/file_tools.dart';
import 'format.dart';
import 'state.dart';
import 'theme.dart';
import 'tools_screen.dart';
import 'widgets.dart';

/// Analysis → Duplicates: tracks that sound the same (Gemini Embedding
/// vectors, cosine ≥ 0.96), and tracks that fit a crate. Searched in
/// memory on this computer. The first tab removes copies of the same song.
class DuplicatesScreen extends ConsumerStatefulWidget {
  const DuplicatesScreen({super.key});
  @override
  ConsumerState<DuplicatesScreen> createState() => _DuplicatesScreenState();
}

class _DuplicatesScreenState extends ConsumerState<DuplicatesScreen> {
  List<DuplicatePair>? _pairs;
  int _tab = 0;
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
    final tabs = SegmentedButton<int>(
      segments: const [
        ButtonSegment(value: 0, label: Text('Same song, by name')),
        ButtonSegment(value: 1, label: Text('Sounds the same')),
      ],
      selected: {_tab},
      onSelectionChanged: (v) => setState(() => _tab = v.first),
    );
    if (_tab == 0) {
      return PageFrame(
        title: 'Duplicates',
        subtitle: FileTool.duplicates.what,
        actions: [tabs],
        scroll: false,
        child: const ToolBody(FileTool.duplicates),
      );
    }
    return PageFrame(
      title: 'Duplicates',
      subtitle:
          'Tracks that sound the same, even with different names, tags or '
          'formats, and tracks that fit a crate. Nothing is deleted here.',
      actions: [tabs],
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
