import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/crates.dart';
import '../services/cloud/gemini_cloud_service.dart';
import 'analyse_screen.dart' show analyseTargetProvider;
import 'discovery_screen.dart' show discoverySeedProvider;
import 'state.dart';
import 'theme.dart';
import 'widgets.dart';

/// Whether the right-hand Assistant panel is open (Ctrl+J).
class AssistantOpenNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void toggle() => state = !state;
  void set(bool v) => state = v;
}

final assistantOpenProvider = NotifierProvider<AssistantOpenNotifier, bool>(
  AssistantOpenNotifier.new,
);

/// A smart-crate rule set from the Assistant's create_smart_crate call, in
/// the rule engine's JSON (core/rules.dart).
Map<String, Object?> rulesFromAction(Map<String, Object?> args) {
  const numeric = {'bpm', 'energy', 'year'};
  return {
    'match': args['match'] == 'any' ? 'any' : 'all',
    'rules': [
      for (final r in (args['rules'] as List? ?? const []))
        if (r is Map)
          () {
            final field = '${r['field']}';
            final op = '${r['op']}';
            final v = '${r['value'] ?? ''}';
            num? n(String x) => num.tryParse(x.trim());
            return <String, Object?>{
              'kind': 'condition',
              'field': field,
              'op': switch (op) {
                'is' => numeric.contains(field) ? 'eq' : 'equals',
                final o => o,
              },
              'value': switch (op) {
                'between' => [n(v) ?? 0, n('${r['value2'] ?? v}') ?? 0],
                _ when numeric.contains(field) => n(v) ?? v,
                _ => v,
              },
            };
          }(),
    ],
  };
}

/// The last turns of a conversation (at most [max]), starting at a plain
/// user message: a turn that answers a dropped tool call can't come first.
List<Map<String, Object?>> trimHistory(
  List<Map<String, Object?>> h, {
  int max = 30,
}) {
  var out = h.length > max ? h.sublist(h.length - max) : [...h];
  bool answersCall(Map<String, Object?> turn) =>
      (turn['parts'] as List? ?? const []).any(
        (p) => p is Map && p['functionResponse'] != null,
      );
  while (out.isNotEmpty &&
      (out.first['role'] != 'user' || answersCall(out.first))) {
    out = out.sublist(1);
  }
  return out;
}

/// A plain-language line for an Action Card.
String describeAction(ActionCard a) => switch (a.name) {
  'create_smart_crate' =>
    'Create the smart crate "${a.args['name'] ?? 'New crate'}" '
        '(${(a.args['rules'] as List?)?.length ?? 0} rule(s))',
  'run_discovery_search' =>
    'Discovery: ${[a.args['seed_artist'], a.args['seed_title']].whereType<String>().join(' – ').ifEmpty('${a.args['description'] ?? 'similar tracks'}')}',
  'queue_cloud_analysis' =>
    'Run the Cloud Analysis crew on '
        '${a.args['scope'] == 'all' ? 'every track' : 'new and incomplete tracks'}',
  _ => a.name,
};

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

class _Msg {
  _Msg(this.mine, this.text, [this.actions = const []]);
  final bool mine;
  final String text;
  final List<ActionCard> actions;
  final done = <int>{};
}

/// The right-hand Assistant: chat with gemini-3.8-flash about the library.
/// It can only propose Action Cards (smart crates, Discovery searches,
/// cloud analysis), which run when the DJ presses them; it has no tool
/// that changes files or settings.
class AssistantPanel extends ConsumerStatefulWidget {
  const AssistantPanel({super.key});
  @override
  ConsumerState<AssistantPanel> createState() => _AssistantPanelState();
}

class _AssistantPanelState extends ConsumerState<AssistantPanel> {
  final _ctl = TextEditingController();
  final _scroll = ScrollController();
  final _msgs = <_Msg>[];
  var _history = <Map<String, Object?>>[];
  bool _busy = false;

  @override
  void dispose() {
    _ctl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _context() {
    final s = ref.read(sessionProvider);
    final n = s.cat.db
        .select("SELECT COUNT(*) AS n FROM tracks WHERE presence='present'")
        .first['n'];
    final genres = s.cat.db.select(
      "SELECT COALESCE(u.genre, t.genre) AS g, COUNT(*) AS n FROM tracks t "
      "LEFT JOIN track_user u ON u.track_id=t.id WHERE t.presence='present' "
      "AND COALESCE(u.genre, t.genre) IS NOT NULL GROUP BY 1 ORDER BY 2 DESC LIMIT 15",
    );
    return [
      'Tracks: $n',
      'Top genres: ${[for (final r in genres) '${r['g']} (${r['n']})'].join(', ')}',
      'Crates: ${[for (final c in s.crates.list().take(30)) c.name].join(', ')}',
    ].join('\n');
  }

  Future<void> _send() async {
    final text = _ctl.text.trim();
    if (text.isEmpty || _busy) return;
    final g = ref.read(sessionProvider).gemini;
    setState(() {
      _msgs.add(_Msg(true, text));
      _ctl.clear();
      _busy = g != null;
    });
    if (g == null) {
      setState(
        () => _msgs.add(
          _Msg(
            false,
            'Turn on Google Gemini and add your API key on the Analyse page '
            'to use the Assistant.',
          ),
        ),
      );
      return;
    }
    try {
      final r = await g.assistantChatAndActions(
        _history,
        text,
        libraryContext: _context(),
      );
      _history = r.history;
      // keep the conversation small
      _history = trimHistory(_history);
      _msgs.add(_Msg(false, r.text, r.actions));
    } on Object catch (e) {
      _msgs.add(_Msg(false, 'Sorry: $e'));
    }
    if (!mounted) return;
    setState(() => _busy = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _run(_Msg m, int i) async {
    final s = ref.read(sessionProvider);
    final a = m.actions[i];
    final ok = await guard(
      () {
        switch (a.name) {
          case 'create_smart_crate':
            s.crates.create(
              CrateInput(
                name: '${a.args['name'] ?? 'Assistant crate'}',
                kind: 'smart',
                rules: rulesFromAction(a.args),
              ),
            );
          case 'run_discovery_search':
            ref
                .read(discoverySeedProvider.notifier)
                .set(
                  [
                    a.args['seed_artist'],
                    a.args['seed_title'],
                  ].whereType<String>().join(' - '),
                );
            ref.read(viewProvider.notifier).go('discovery');
          case 'queue_cloud_analysis':
            ref.read(analyseTargetProvider.notifier).set(null);
            s.runAnalyse(scope: a.args['scope'] == 'all' ? 'all' : 'new');
            ref.read(viewProvider.notifier).go('analyse');
        }
        return true;
      },
      done: 'Done.',
      bump: ref,
    );
    if (ok == true && mounted) setState(() => m.done.add(i));
  }

  @override
  Widget build(BuildContext context) {
    final t = DjTokens.of(context);
    final text = Theme.of(context).textTheme;
    return Material(
      color: t.panel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.x4,
              Space.x3,
              Space.x2,
              Space.x2,
            ),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_outlined, color: t.accent),
                const SizedBox(width: Space.x2),
                Expanded(child: Text('Assistant', style: text.titleMedium)),
                IconButton(
                  tooltip: 'Close (Ctrl+J)',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () =>
                      ref.read(assistantOpenProvider.notifier).set(false),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _msgs.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(Space.x4),
                    child: HintText(
                      'Ask about your library: "make a crate of afro house '
                      'between 118 and 124 BPM", "find tracks like this one", '
                      '"analyse my new music". The Assistant only proposes; '
                      'nothing happens until you press a card. It cannot '
                      'change your files or settings.',
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(Space.x3),
                    itemCount: _msgs.length,
                    itemBuilder: (c, i) {
                      final m = _msgs[i];
                      return Align(
                        alignment: m.mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: Space.x2),
                          padding: const EdgeInsets.all(Space.x3),
                          constraints: const BoxConstraints(maxWidth: 320),
                          decoration: BoxDecoration(
                            color: m.mine
                                ? t.tint(t.accent, 0.15)
                                : t.tint(t.text, 0.05),
                            borderRadius: Radii.small,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (m.text.isNotEmpty) SelectableText(m.text),
                              for (final (k, a) in m.actions.indexed)
                                Card(
                                  margin: const EdgeInsets.only(top: Space.x2),
                                  child: ListTile(
                                    dense: true,
                                    leading: Icon(
                                      m.done.contains(k)
                                          ? Icons.check_circle
                                          : Icons.bolt_outlined,
                                      color: t.accent,
                                    ),
                                    title: Text(describeAction(a)),
                                    trailing: m.done.contains(k)
                                        ? null
                                        : FilledButton(
                                            onPressed: () => _run(m, k),
                                            child: const Text('Do it'),
                                          ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_busy) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.all(Space.x3),
            child: TextField(
              controller: _ctl,
              minLines: 1,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'Ask the Assistant…',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.send),
                  onPressed: _busy ? null : _send,
                ),
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
        ],
      ),
    );
  }
}
