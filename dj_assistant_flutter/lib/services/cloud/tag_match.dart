/// Deciding whether an online answer is the same song, and which parts of it
/// may correct the DJ's own tags. Ported from CrateMate (MIT).
///
/// All pure functions: no network, no catalogue.
library;

import '../../core/text.dart';

/// Below this an answer is not the same song and is not used at all.
const matchAt = 0.6;

/// From here an answer may also correct the artist and title.
const sureAt = 0.8;

/// How close a corrected title must be to the one it replaces: enough for
/// capitals, punctuation and typing mistakes, not for a different title.
const titleCloseAt = 0.7;

/// One record from an online source, before it is matched.
class SourceRecord {
  const SourceRecord({
    required this.title,
    required this.artist,
    this.album,
    this.albumId,
    this.year,
    this.genre,
    this.artworkUrl,
    this.videoId,
    this.peerIds = const [],
    this.official = true,
    this.untrusted = false,
  });
  final String title, artist;
  final String? album, albumId, genre, artworkUrl, videoId;
  final int? year;

  /// Other videos of the same track.
  final List<String> peerIds;
  final bool official;

  /// Named by whoever uploaded it: good for genre words, never for names.
  final bool untrusted;
}

/// How alike two strings are, 0–1: twice the characters in common blocks
/// over the total length (Ratcliff/Obershelp, as Python's difflib).
double similarity(String a, String b) {
  if (a.isEmpty && b.isEmpty) return 1;
  if (a.isEmpty || b.isEmpty) return 0;
  final at = <int, List<int>>{};
  for (var j = 0; j < b.length; j++) {
    (at[b.codeUnitAt(j)] ??= []).add(j);
  }
  int common(int alo, int ahi, int blo, int bhi) {
    if (alo >= ahi || blo >= bhi) return 0;
    var bi = alo, bj = blo, size = 0;
    var before = <int, int>{};
    for (var i = alo; i < ahi; i++) {
      final here = <int, int>{};
      for (final j in at[a.codeUnitAt(i)] ?? const <int>[]) {
        if (j < blo) continue;
        if (j >= bhi) break;
        final k = here[j] = (before[j - 1] ?? 0) + 1;
        if (k > size) {
          bi = i - k + 1;
          bj = j - k + 1;
          size = k;
        }
      }
      before = here;
    }
    if (size == 0) return 0;
    return size +
        common(alo, bi, blo, bj) +
        common(bi + size, ahi, bj + size, bhi);
  }

  return 2 * common(0, a.length, 0, b.length) / (a.length + b.length);
}

final _mixWords = RegExp(
  r'\b(original\s+mix|extended(\s+mix)?|club\s+mix|radio\s+(mix|edit)|'
  r'vip|dub|acapella|instrumental|edit|remaster(ed)?)\b',
  caseSensitive: false,
);
final _featToEnd = RegExp(
  r'\b(feat\.?|ft\.?|featuring)\s+.*$',
  caseSensitive: false,
);
final _brackets = RegExp(r'\s*[(\[][^)\]]+[)\]]\s*');
final _space = RegExp(r'\s+');

/// A title with mix names, credits and brackets removed, for comparing.
String cleanTitle(String s) =>
    fold(s)
        .replaceAll(_brackets, ' ')
        .replaceAll(_mixWords, '')
        .replaceAll(_featToEnd, '')
        .replaceAll(_space, ' ')
        .trim();

const _compilationWords = [
  'dj mix',
  '(mixed)',
  'top 100',
  'open air',
  'ibiza spring',
  'ibiza summer',
  'edc ',
  'festival',
  ' various',
  'compilation',
  'residents b4b',
  'house hotties',
];

/// Is [album] a DJ mix, festival set or compilation, not the track's own
/// release?
bool isCompilation(String? album) {
  final a = (album ?? '').toLowerCase();
  return _compilationWords.any(a.contains);
}

/// The record that is most surely [artist] – [title], and how sure (0–1).
///
/// The track's own release comes before compilations, and the earliest
/// release before later ones. A different artist with the same title is
/// never good enough.
(SourceRecord?, double) bestMatch(
  List<SourceRecord> records,
  String artist,
  String title,
) {
  final want = cleanTitle(title), by = fold(artist).trim();
  final sorted = [...records.indexed]
    ..sort((x, y) {
      final c = (isCompilation(x.$2.album) ? 1 : 0).compareTo(
        isCompilation(y.$2.album) ? 1 : 0,
      );
      if (c != 0) return c;
      final d = (x.$2.year ?? 9999).compareTo(y.$2.year ?? 9999);
      return d != 0 ? d : x.$1.compareTo(y.$1);
    });
  SourceRecord? best;
  var score = 0.0;
  for (final (_, r) in sorted) {
    var s = similarity(want, cleanTitle(r.title));
    if (by.isNotEmpty) {
      final theirs = fold(r.artist).trim();
      final alike = similarity(by, theirs);
      final contains =
          theirs.isNotEmpty && (theirs.contains(by) || by.contains(theirs));
      if (!contains && alike < sureAt) {
        // surely someone else below a half; in between, the title must be
        // near perfect to make up for the doubt
        s *= alike < 0.5 ? 0.4 : alike;
      }
    }
    if (s > score) {
      score = s;
      best = r;
    }
  }
  return score >= matchAt ? (best, score) : (null, 0);
}

/// "Name (NZ)" without the country, as it is searched for.
String searchArtist(String artist) =>
    artist.replaceFirst(RegExp(r'\s*\([^)]+\)\s*$'), '').trim();

const _versionWords =
    r'mix|mixed|remix|edit|dub|version|extended|original|radio|club|vip|'
    r'instrumental|vocal|acapella|rework|bootleg|remaster(?:ed)?';
final _versionParens = RegExp(
  '\\s*[(\\[][^)\\]]*\\b(?:$_versionWords)\\b[^)\\]]*[)\\]]',
  caseSensitive: false,
);
final _versionDash = RegExp(
  '\\s*[-–]\\s+[^-–]*\\b(?:$_versionWords)\\b.*\$',
  caseSensitive: false,
);
final _collabParens = RegExp(
  r'\s*[(\[][^)\]]*\b(?:feat\.?|ft\.?|featuring|with|vs\.?|versus)(?![\w])[^)\]]*[)\]]',
  caseSensitive: false,
);
final _featTail = RegExp(
  r'\s+(?:feat\.?|ft\.?|featuring)\s.*$',
  caseSensitive: false,
);

/// [title] split into the bare title and everything that names the mix or
/// the guests ("(Extended Mix)", "feat. X"), so a correction touches only
/// the bare title.
(String, String) splitTitle(String title) {
  var base = title;
  final cut = <(int, String)>[];
  for (final re in [_versionParens, _collabParens, _versionDash, _featTail]) {
    for (final m in re.allMatches(base)) {
      cut.add((title.indexOf(m[0]!), m[0]!));
    }
    base = base.replaceAll(re, '');
  }
  cut.sort((a, b) => a.$1.compareTo(b.$1));
  return (
    base.replaceAll(_space, ' ').trim(),
    [for (final c in cut) c.$2.trim()].join(' '),
  );
}

final _notWord = RegExp(r'[^\p{L}\p{N}\s]', unicode: true);
String _bare(String s) =>
    fold(s).replaceAll(_notWord, '').replaceAll(_space, ' ').trim();

final _artistSep = RegExp(
  r'\s*(?:&|,|;|/|\+|\bx\b|\bvs\.?(?=\s)|\bfeat\.?(?=\s)|\bft\.?(?=\s)|'
  r'\bfeaturing\b|\bwith\b|\band\b)\s*',
  caseSensitive: false,
);

/// The single artists of a credit, folded.
List<String> artistNames(String credit) => [
  for (final a in credit.split(_artistSep))
    if (a.trim().isNotEmpty) fold(a).replaceAll(_space, ' ').trim(),
];

/// Would writing [theirs] lose an artist that [mine] names? Losing "(NZ)"
/// counts too; adding artists and changing capitals do not.
bool dropsArtist(String mine, String theirs) {
  final t = artistNames(theirs);
  return artistNames(mine).any((m) => !t.any((x) => m == x || x.contains(m)));
}

/// The artist to write, or null to keep [mine]: only from a sure, trusted
/// match, and never one that drops a name.
String? correctedArtist(String mine, String theirs, double sure) {
  final t = theirs.trim();
  if (sure < sureAt || t.isEmpty || t == mine.trim()) return null;
  if (mine.trim().isNotEmpty && dropsArtist(mine, t)) return null;
  return t;
}

/// The title to write, or null to keep [mine]: only from a sure, trusted
/// match and a close variant of the same title. Mix names and guests in
/// [mine] are kept.
String? correctedTitle(String mine, String theirs, double sure) {
  if (sure < sureAt) return null;
  final (base, rest) = splitTitle(mine);
  final (better, _) = splitTitle(theirs);
  if (better.isEmpty || base.isEmpty) return null;
  if (similarity(_bare(better), _bare(base)) < titleCloseAt) return null;
  final out = rest.isEmpty ? better : '$better $rest';
  return out == mine.trim() ? null : out;
}
