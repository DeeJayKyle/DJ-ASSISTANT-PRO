import 'discovery.dart';

/// Tracklists of DJ mixes ("12:34 Artist - Title" in a video's description
/// or comments). The patterns follow CrateLoom's set import (Apache-2.0).

final _lead = RegExp(
  r'^\s*(?:\[|\()?((?:\d{1,3}:)?\d{1,3}:\d{2})(?:\]|\))?\s*[–—-]?\s+(.+)$',
);
final _trail = RegExp(
  r'^\s*(.+?)\s+(?:[–—-]\s*)?[\[(]?((?:\d{1,3}:)?\d{1,3}:\d{2})[\])]?\s*$',
);
final _sep = RegExp(r'\s+[-–—]\s+');
final _link = RegExp(r'https://[^\s<>]+');
final _versionCredit = RegExp(
  r'\b(edit|remix|mix|flip|refunk|rework|bootleg|version|blend)$',
  caseSensitive: false,
);
final _unknown = RegExp(
  r'^(?:ID|unknown)(?:\s*[-–—x/]\s*ID)?[\s?]*$',
  caseSensitive: false,
);

/// One line of a mix's tracklist.
class MixLine {
  const MixLine(this.atSec, this.artist, this.title, {this.unknown = false});
  final int? atSec;
  final String artist, title;

  /// "ID - ID": a track the DJ did not name.
  final bool unknown;

  TracklistLine get line => TracklistLine(artist, title);
}

/// "1:02:03" → 3723 seconds; null when minutes or seconds are 60 or more.
int? mixTimestamp(String v) {
  final parts = [for (final x in v.split(':')) int.parse(x)];
  if (parts.last >= 60 || (parts.length == 3 && parts[1] >= 60)) return null;
  var s = 0;
  for (final x in parts) {
    s = s * 60 + x;
  }
  return s;
}

MixLine? _item(int? at, String label) {
  label = label
      .replaceAll(_link, '')
      .trim()
      .replaceAll(RegExp(r'^[\s|\-–—]+|[\s|\-–—]+$'), '');
  final unknown = _unknown.hasMatch(label);
  final pair = label.split(_sep);
  var artist = '', title = label;
  if (pair.length >= 2 && pair[0].isNotEmpty) {
    artist = pair[0];
    title = pair.sublist(1).join(' - ');
  }
  if (title.isEmpty) return null;
  // "Artist - Song Name Remix - Remixer" style credits
  final parts = title.split(_sep);
  if (parts.length >= 2 &&
      artist.isNotEmpty &&
      _versionCredit.hasMatch(parts[0])) {
    title = '$artist (${parts[0]})';
    artist = parts.sublist(1).join(' - ');
  }
  return MixLine(at, artist.trim(), title.trim(), unknown: unknown);
}

/// The timestamped lines of [text], in order. Lines with no artist (and
/// unnamed "ID - ID" tracks, unless [includeUnknown]) are left out.
List<MixLine> parseMixTracklist(String text, {bool includeUnknown = false}) {
  final out = <MixLine>[];
  for (var l in text.split(RegExp(r'\r?\n'))) {
    l = l.replaceFirst(RegExp(r'^\s*(?:\d{1,3}[.)]\s*|[•*]\s*)'), '').trim();
    String stamp, label;
    if (_lead.firstMatch(l) case final m?) {
      stamp = m.group(1)!;
      label = m.group(2)!;
    } else if (_trail.firstMatch(l) case final m?) {
      label = m.group(1)!;
      stamp = m.group(2)!;
    } else {
      continue;
    }
    final at = mixTimestamp(stamp);
    final it = _item(at, label);
    if (at == null || it == null) continue;
    if (it.unknown ? includeUnknown : it.artist.isNotEmpty) out.add(it);
  }
  return out;
}

/// The best tracklist among a video's description and comments: the one
/// with the most named tracks (a description needs only 3, a comment 5).
List<MixLine> bestMixTracklist(String description, List<String> comments) {
  var best = parseMixTracklist(description);
  if (best.length >= 3) return best;
  for (final c in comments) {
    final t = parseMixTracklist(c);
    if (t.length >= 5 && t.length > best.length) best = t;
  }
  return best;
}
