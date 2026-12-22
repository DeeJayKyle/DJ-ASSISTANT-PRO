import 'dart:io';
import 'dart:typed_data';

import '../../core/autopilot.dart';
import '../../core/catalogue.dart';
import '../../core/jobs.dart';
import '../../core/safe_write.dart';
import '../../core/tag_writer.dart';
import '../../online/online.dart';
import 'tag_race.dart';

/// Cover art: tracks whose files have no picture get the release cover the
/// tag sources found (YouTube Music, or a YouTube art track), embedded through
/// the same verified path as every tag edit. A picture already in a file is never
/// replaced. Idea credited to CrateMate (MIT, Zack Lagerstrom).

/// Add covers by itself after the crew? On with Autopilot unless set.
bool autoCoverArtOn(Catalogue cat) =>
    (cat.getSetting('auto_artwork') ?? (autopilotOn(cat) ? '1' : '0')) == '1';

/// Smallest cover worth embedding, in pixels on each side.
const minCoverSide = 200;

/// How long "no cover found" stands before a track is tried again.
const coverRetryAfter = Duration(days: 30);

/// Is [b] a usable cover: JPEG or PNG, not tiny, at most 4 MB?
bool usableCover(Uint8List b) {
  if (imageMime(b) == null || b.length < 2000 || b.length > 4 << 20) {
    return false;
  }
  final s = imageSize(b);
  return s == null || (s.$1 >= minCoverSide && s.$2 >= minCoverSide);
}

class CoverArtResult {
  int added = 0, hadOne = 0, notFound = 0, failed = 0;
  final errors = <String>[];
  String get summary => [
    if (added > 0) 'added cover art to $added file(s)',
    if (notFound > 0) 'no cover found for $notFound',
    if (failed > 0) '$failed could not be changed',
  ].join(', ');
}

/// Tracks of [ids] (all tracks when null) not yet checked for a cover, or
/// whose "not found" is older than [coverRetryAfter].
List<int> coverArtDue(Catalogue cat, [List<int>? ids]) {
  final old = nowMs() - coverRetryAfter.inMilliseconds;
  final rows = cat.db.select(
    "SELECT t.id FROM tracks t LEFT JOIN cover_art c ON c.track_id=t.id "
    "WHERE t.presence='present' AND COALESCE(t.media_kind,'audio')<>'video' "
    "AND (c.track_id IS NULL OR (c.status IN ('none','failed') AND c.checked_at<?)) "
    'ORDER BY t.id',
    [old],
  );
  final want = ids?.toSet();
  return [
    for (final r in rows)
      if (want == null || want.contains(r['id'] as int)) r['id'] as int,
  ];
}

/// Adds the release cover to every file of [ids] that has none. [race]
/// answers from its cache first, then asks YouTube Music and YouTube.
Future<CoverArtResult> addMissingCovers(
  Catalogue cat,
  Online online,
  SafeWriteService writer,
  List<int> ids, {
  required TagRace race,
  JobProgress? progress,
}) async {
  final res = CoverArtResult();
  if (!writer.enabled || ids.isEmpty) return res;
  progress?.total = ids.length;
  final images = <String, Uint8List?>{}; // url → image, shared by an album
  void mark(int id, String status, [String? detail]) => cat.db.execute(
    'INSERT OR REPLACE INTO cover_art (track_id, status, detail, checked_at) '
    'VALUES (?,?,?,?)',
    [id, status, detail, nowMs()],
  );
  for (final id in ids) {
    if (await progress?.checkpoint() ?? false) break;
    progress?.message = 'Cover art: ${res.added} added so far…';
    final rows = cat.db.select(
      'SELECT t.path, COALESCE(u.artist, t.artist) AS artist, '
      'COALESCE(u.title, t.title) AS title FROM tracks t '
      'LEFT JOIN track_user u ON u.track_id=t.id WHERE t.id=?',
      [id],
    );
    if (rows.isEmpty) continue;
    final r = rows.first;
    final path = r['path'] as String;
    final kind = writableKind(path);
    if (kind == null || !File(path).existsSync()) {
      mark(id, 'skipped', 'format');
      progress?.tick();
      continue;
    }
    try {
      if (hasArtwork(path, kind)) {
        res.hadOne++;
        mark(id, 'had');
        progress?.tick();
        continue;
      }
    } on Object {
      mark(id, 'skipped', 'unreadable');
      progress?.tick();
      continue;
    }
    final artist = (r['artist'] as String?)?.trim() ?? '';
    final title = (r['title'] as String?)?.trim() ?? '';
    if (artist.isEmpty || title.isEmpty) {
      res.notFound++;
      mark(id, 'none', 'no artist or title');
      progress?.tick();
      continue;
    }
    Uint8List? image;
    final url = await race.cover(artist, title);
    if (url != null && url.startsWith('https://')) {
      if (!images.containsKey(url)) {
        if (images.length > 64) images.remove(images.keys.first);
        try {
          final b = await online.fetchBytes(url);
          images[url] = usableCover(b) ? b : null;
        } on Object catch (e) {
          images[url] = null;
          if (res.errors.length < 20) res.errors.add('$e');
        }
      }
      image = images[url];
    }
    if (image == null) {
      res.notFound++;
      mark(id, 'none');
      progress?.tick();
      continue;
    }
    try {
      final change = writer.addArtwork(id, image);
      if (change == null) {
        mark(id, 'skipped');
      } else {
        res.added++;
        mark(id, 'added', '$change');
      }
      progress?.tick();
    } on Object catch (e) {
      res.failed++;
      if (res.errors.length < 20) res.errors.add('$e');
      mark(id, 'failed', '$e');
      progress?.tick(ok: false);
    }
  }
  return res;
}

/// The whole library's missing covers as a background job.
JobBody coverArtJob(
  String dbPath,
  String dataDir, {
  required Online Function() makeOnline,
  required Secrets Function() makeSecrets,
}) => (ctx) async {
  final cat = Catalogue.open(dbPath);
  try {
    final writer = SafeWriteService(cat, dataDir);
    if (!writer.enabled) {
      ctx.message = 'Writing to music files is turned off (Settings → Safety), so no cover was added.';
      return;
    }
    final online = makeOnline();
    final race = TagRace.forCatalogue(cat, online, makeSecrets());
    final res = await addMissingCovers(
      cat,
      online,
      writer,
      coverArtDue(cat),
      race: race,
      progress: ctx,
    );
    race.close(cat);
    final m = res.summary.isEmpty
        ? 'Every file that could take a cover already has one.'
        : '${res.summary[0].toUpperCase()}${res.summary.substring(1)}.';
    ctx
      ..message = m
      ..result = {
        'added': res.added,
        'not_found': res.notFound,
        'failed': res.failed,
        'summary': m,
      };
  } finally {
    cat.close();
  }
};
