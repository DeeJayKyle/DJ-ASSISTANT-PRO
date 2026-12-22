/// The genre list tags are filed under, and the other spellings that map
/// onto it (ported from CrateMate, MIT).
///
/// Every online source's genre goes through [canonicalGenre], so "tech-house"
/// and "Tech House" end up as one genre. A genre that is not on the list is
/// kept as it was found.
library;

const djGenres = [
  'House',
  'Deep House',
  'Tech House',
  'Progressive House',
  'Afro House',
  'Techno',
  'Hard Techno',
  'Minimal Techno',
  'Acid Techno',
  'Drum & Bass',
  'Liquid DnB',
  'Jump Up',
  'Neurofunk',
  'Trance',
  'Progressive Trance',
  'Psytrance',
  'Uplifting Trance',
  'Breaks',
  'Breakbeat',
  'UK Garage',
  'Speed Garage',
  'Dubstep',
  'Riddim',
  'Future Bass',
  'Electro',
  'Electronica',
  'Downtempo',
  'Ambient',
  'Disco',
  'Nu-Disco',
  'Italo Disco',
  'Hardcore',
  'Hardstyle',
  // beyond electronic music: genres DJs file under too
  'Afrobeats',
  'Amapiano',
  'Gqom',
  'Bongo Flava',
  'Hip Hop',
  'R&B',
  'Dancehall',
  'Reggae',
  'Reggaeton',
];

/// Other spellings, as seen in YouTube tags and store listings.
const genreAliases = {
  'dnb': 'Drum & Bass',
  'd&b': 'Drum & Bass',
  'd n b': 'Drum & Bass',
  'drum and bass': 'Drum & Bass',
  'drum n bass': 'Drum & Bass',
  "drum'n'bass": 'Drum & Bass',
  'drumandbass': 'Drum & Bass',
  'liquid drum and bass': 'Liquid DnB',
  'liquid funk': 'Liquid DnB',
  'jumpup': 'Jump Up',
  'techhouse': 'Tech House',
  'deephouse': 'Deep House',
  'afrohouse': 'Afro House',
  'progressive': 'Progressive House',
  'ukg': 'UK Garage',
  '2 step': 'UK Garage',
  'psy trance': 'Psytrance',
  'psy': 'Psytrance',
  'goa': 'Psytrance',
  'nudisco': 'Nu-Disco',
  'italo': 'Italo Disco',
  'hard style': 'Hardstyle',
  'breakbeats': 'Breakbeat',
  'brostep': 'Dubstep',
  'acid': 'Acid Techno',
  'chillout': 'Downtempo',
  'chill out': 'Downtempo',
  'afrobeat': 'Afrobeats',
  'afro beats': 'Afrobeats',
  'afropop': 'Afrobeats',
  'afro pop': 'Afrobeats',
  'naija': 'Afrobeats',
  'hiphop': 'Hip Hop',
  'rap': 'Hip Hop',
  'rnb': 'R&B',
  'r and b': 'R&B',
};

/// Lower case, with spaces, dashes and underscores all one space.
String _norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), ' ').trim();

final _words = {
  for (final g in djGenres) _norm(g): g,
  for (final e in genreAliases.entries) _norm(e.key): e.value,
};

final _wordRe = () {
  final w = _words.keys.toList()..sort((a, b) => b.length - a.length);
  return RegExp(
    "(?<![\\p{L}\\p{N}_&'])(${w.map(RegExp.escape).join('|')})(?![\\p{L}\\p{N}_&'])",
    unicode: true,
  );
}();

/// The list's genre for [raw], or null when it names none exactly.
String? listedGenre(String raw) => _words[_norm(raw)];

/// [raw] as it should be written: the list's spelling when it is on the
/// list ("Afrobeats / Afro-Pop" is its first genre), otherwise as found,
/// with capitals when it was all lower case. Null when empty.
String? canonicalGenre(String? raw) {
  final whole = raw?.trim() ?? '';
  if (whole.isEmpty) return null;
  if (listedGenre(whole) case final g?) return g;
  final first = whole.split(RegExp(r'\s*[/,;|]\s*')).first.trim();
  if (first.isEmpty) return null;
  if (listedGenre(first) case final g?) return g;
  return first == first.toLowerCase()
      ? first
            .split(' ')
            .map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1))
            .join(' ')
      : first;
}

/// The genre a video's tags agree on most, or null when none names one.
///
/// A tag that is exactly a genre ("tech house") counts double a tag that
/// mentions one ("best tech house 2024"); ties go to the more specific name
/// ("Tech House" over "House").
String? genreFromWords(Iterable<String> words) {
  final votes = <String, int>{};
  for (final raw in words) {
    final w = _norm(raw);
    final found = [for (final m in _wordRe.allMatches(w)) m[1]!];
    if (found.isEmpty) continue;
    final longest = found.reduce((a, b) => b.length > a.length ? b : a);
    final g = _words[longest]!;
    votes[g] = (votes[g] ?? 0) + (_words.containsKey(w) ? 2 : 1);
  }
  String? best;
  for (final g in votes.keys) {
    if (best == null ||
        votes[g]! > votes[best]! ||
        (votes[g] == votes[best] && g.length > best.length)) {
      best = g;
    }
  }
  return best;
}
