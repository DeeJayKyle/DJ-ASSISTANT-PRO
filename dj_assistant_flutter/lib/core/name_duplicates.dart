import 'dart:isolate';
import 'dart:math' as math;

import 'catalogue.dart';
import 'text.dart';

/// Duplicates by name: the same song saved more than once under slightly
/// different names ("A & B" vs "B, A", "feat." credits, typos), found
/// without any online service. The two passes follow CrateMate (MIT, Zack
/// Lagerstrom): an exact canonical key, then near matches (≥ 92 % alike)
/// among the rest. Unlike CrateMate, the version is part of the key, so a
/// remix, edit or extended mix is never taken for the original.

/// How alike two names must be in the second pass.
const nameDuplicateSimilarity = 0.92;

/// (artists, base title, version) of a track, normalised for comparing.
(String, String, String) nameKey(String artist, String title) {
  var a = fold(artist);
  for (final pat in [' feat. ', ' feat ', ' ft. ', ' ft ', ' featuring ']) {
    final i = a.indexOf(pat);
    if (i >= 0) a = a.substring(0, i);
  }
  final parts =
      a
          .split(RegExp(r'\s*(?:[,&;/+]|\bx\b|\band\b|\bvs\.?)\s*'))
          .map((x) => baseTitle(x))
          .where((x) => x.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
  return (parts.join(' '), baseTitle(title), _version(title));
}

final _brackets = RegExp(r'[(\[{]([^)\]}]*)[)\]}]');
final _plainVersion = RegExp(
  r'\b(original|extended|club|radio|short|long|full|edit|mix|version|cut|'
  r'dub|remix|rmx|remaster(ed)?|the|\d{4})\b',
);

/// The version part of a title. A named remix keeps its name, so "(Skrillex
/// Remix)" and "(Bob Sinclar Remix)" are two different tracks.
String _version(String title) {
  final label = detectVersionLabels(title)?.toLowerCase();
  if (label == null) return '';
  final f = fold(title);
  final dash = f.lastIndexOf(' - ');
  final parts = [
    for (final m in _brackets.allMatches(f)) m[1]!,
    if (dash >= 0) f.substring(dash + 3).replaceAll(_brackets, ' '),
  ];
  final names = [
    for (final x in parts)
      if (detectVersionLabels('($x)') != null)
        baseTitle(x.replaceAll(_plainVersion, ' ')),
  ].where((x) => x.isNotEmpty).toList()..sort();
  return names.isEmpty ? label : '$label ${names.join(' ')}';
}

/// Levenshtein distance of [a] and [b], or more than [max] (as max + 1)
/// once it is sure to exceed it.
int boundedDistance(String a, String b, int max) {
  if ((a.length - b.length).abs() > max) return max + 1;
  var prev = List<int>.generate(b.length + 1, (j) => j);
  var cur = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    cur[0] = i;
    var best = cur[0];
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      cur[j] = math.min(
        math.min(cur[j - 1] + 1, prev[j] + 1),
        prev[j - 1] + cost,
      );
      if (cur[j] < best) best = cur[j];
    }
    if (best > max) return max + 1;
    final t = prev;
    prev = cur;
    cur = t;
  }
  return prev[b.length];
}

/// 0–1: one minus the edit distance over the longer length.
double nameSimilarity(String a, String b) {
  final n = math.max(a.length, b.length);
  if (n == 0) return 1;
  final max = ((1 - nameDuplicateSimilarity) * n).floor();
  final d = boundedDistance(a, b, max);
  return d > max ? 0 : 1 - d / n;
}

class NameDuplicateGroup {
  const NameDuplicateGroup(this.ids, {this.fuzzy = false});
  final List<int> ids;

  /// Found by the near-match pass, not the exact key.
  final bool fuzzy;
}

/// Groups of [tracks] ((id, artist, title)) that are the same song by name.
/// Pure: run it in an isolate for big libraries.
List<NameDuplicateGroup> findNameDuplicates(
  List<(int, String, String)> tracks,
) {
  final byKey = <(String, String, String), List<int>>{};
  for (final (id, a, t) in tracks) {
    final k = nameKey(a, t);
    if (k.$1.isEmpty || k.$2.isEmpty) continue;
    (byKey[k] ??= []).add(id);
  }
  final out = <NameDuplicateGroup>[
    for (final ids in byKey.values)
      if (ids.length > 1) NameDuplicateGroup(ids),
  ];
  // near matches among keys with one track, same version, bucketed by the
  // first letter and compared only with similar lengths
  final singles = [
    for (final e in byKey.entries)
      if (e.value.length == 1) (e.key, e.value.first),
  ];
  final buckets = <String, List<((String, String, String), int)>>{};
  for (final s in singles) {
    (buckets['${s.$1.$1[0]}|${s.$1.$3}'] ??= []).add(s);
  }
  for (final b in buckets.values) {
    b.sort((x, y) => _str(x.$1).length.compareTo(_str(y.$1).length));
    final used = <int>{};
    for (var i = 0; i < b.length; i++) {
      if (used.contains(i)) continue;
      final si = _str(b[i].$1);
      final group = [b[i].$2];
      for (var j = i + 1; j < b.length; j++) {
        final sj = _str(b[j].$1);
        // sorted by length: once too long, every later one is too
        if (sj.length * nameDuplicateSimilarity > si.length) break;
        if (used.contains(j)) continue;
        // "Part 1" and "Part 2" are different tracks
        if (_digits(si) != _digits(sj)) continue;
        if (nameSimilarity(si, sj) >= nameDuplicateSimilarity) {
          group.add(b[j].$2);
          used.add(j);
        }
      }
      if (group.length > 1) out.add(NameDuplicateGroup(group, fuzzy: true));
    }
  }
  return out;
}

String _digits(String s) =>
    RegExp(r'\d+').allMatches(s).map((m) => m[0]).join(' ');

String _str((String, String, String) k) => '${k.$1} ${k.$2}';

/// The present audio tracks with an artist and title, for
/// [findNameDuplicates].
List<(int, String, String)> nameDuplicateInput(Catalogue cat) => [
  for (final r in cat.db.select(
    'SELECT t.id, COALESCE(u.artist, t.artist) AS a, COALESCE(u.title, t.title) AS ti '
    'FROM tracks t LEFT JOIN track_user u ON u.track_id=t.id '
    "WHERE t.presence='present' AND COALESCE(t.media_kind,'audio')<>'video'",
  ))
    if ((r['a'] as String?)?.trim().isNotEmpty == true &&
        (r['ti'] as String?)?.trim().isNotEmpty == true)
      (r['id'] as int, r['a'] as String, r['ti'] as String),
];

/// [findNameDuplicates] in a fresh isolate (top-level, so the closure
/// carries nothing but [tracks]).
Future<List<NameDuplicateGroup>> findNameDuplicatesInBackground(
  List<(int, String, String)> tracks,
) => Isolate.run(() => findNameDuplicates(tracks));
