import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/autopilot.dart';
import '../../core/catalogue.dart';
import '../../core/jobs.dart';
import '../../core/safe_write.dart';
import '../../core/tag_writer.dart';
import '../../online/online.dart';
import 'online_metadata_service.dart';

/// Cover art: tracks whose files have no picture get the release cover the
/// Librarian found (Deezer, Apple iTunes or Discogs), embedded through the
/// same verified path as every tag edit. A picture already in a file is never
/// replaced. Idea credited to CrateMate (MIT, Zack Lagerstrom).

/// Add covers by itself after the crew? On with Autopilot unless set.
bool autoCoverArtOn(Catalogue cat) =>
    (cat.getSetting('auto_artwork') ?? (autopilotOn(cat) ? '1' : '0')) == '1';

/// Smallest cover worth embedding, in pixels on each side.
const minCoverSide = 200;

/// How long "no cover found" stands before a track is tried again.
const coverRetryAfter = Duration(days: 30);

const _rank = {'deezer': 0, 'itunes': 1, 'discogs': 2};

/// Cover links among [candidates], best first: the track's own album first,
/// then Deezer (1000 px), Apple (600 px), Discogs.
List<String> coverUrls(List<MetadataCandidate> candidates, String? album) {
  String norm(String? s) =>
      (s ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
  final want = norm(album);
  final c = [
    for (final x in candidates)
      if ((x.artworkUrl ?? '').startsWith('https://')) x,
  ];
  int score(MetadataCandidate x) =>
      (want.isNotEmpty && norm(x.album) == want ? 0 : 10) +
      (_rank[x.provider] ?? 5);
  c.sort((a, b) => score(a).compareTo(score(b)));
  return [
    ...{for (final x in c) x.artworkUrl!},
  ];
}

/// Every cached Librarian answer for this artist and title.
List<MetadataCandidate> cachedCandidates(
  Catalogue cat,
  String artist,
  String title,
) {
  final out = <MetadataCandidate>[];
  for (final r in cat.db.select(
    'SELECT candidates_json FROM metadata_lookup_cache WHERE lookup_key=?',
    [LookupCache.keyOf(artist, title)],
  )) {
    try {
      for (final j in jsonDecode(r['candidates_json'] as String) as List) {
        final m = MetadataCandidate.fromJson(j);
        if (m != null) out.add(m);
      }
    } on Object {
      // a damaged cache row only means no cover from it
    }
  }
  return out;
}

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

/// Adds the release cover to every file of [ids] that has none. Covers come
/// from the Librarian's cached answers; with [lookup], a track with none
/// cached is looked up (Deezer and Apple first; no BPM services asked).
Future<CoverArtResult> addMissingCovers(
  Catalogue cat,
  Online online,
  SafeWriteService writer,
  List<int> ids, {
  OnlineMetadataService? lookup,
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
      'SELECT path, artist, title, album FROM tracks WHERE id=?',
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
    var cands = cachedCandidates(cat, artist, title);
    if (coverUrls(cands, r['album'] as String?).isEmpty && lookup != null) {
      try {
        cands = (await lookup.lookup(
          artist,
          title,
          needBpmKey: false,
        )).candidates;
      } on Object catch (e) {
        res.errors.add('$e');
      }
    }
    Uint8List? image;
    for (final url in coverUrls(cands, r['album'] as String?).take(3)) {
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
      if (image != null) break;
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

/// The whole library's missing covers as a background job: cached covers
/// first, the Librarian asked for the rest.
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
    final lib = OnlineMetadataService.forCatalogue(cat, online, makeSecrets())
      ..cache = LookupCache(cat);
    final res = await addMissingCovers(
      cat,
      online,
      writer,
      coverArtDue(cat),
      lookup: lib,
      progress: ctx,
    );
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
