import 'dart:convert';

import '../../core/catalogue.dart';
import '../../core/crates.dart';
import '../../core/serato_library.dart';
import '../../core/settings.dart';
import '../../online/online.dart';
import 'discovery.dart';
import 'mix_tracklist.dart';
import 'gemini_cloud_service.dart';

/// A playlist or album link, understood.
class PlaylistRef {
  const PlaylistRef(this.source, this.kind, this.id);

  /// 'spotify' or 'youtube'.
  final String source;

  /// 'playlist' or 'album'.
  final String kind;
  final String id;

  String get label => switch ((source, kind)) {
    ('spotify', 'album') => 'Spotify album',
    ('spotify', _) => 'Spotify playlist',
    _ => 'YouTube playlist',
  };
}

/// Reads a pasted link: Spotify playlist and album links (web, app and
/// `spotify:` URIs) and YouTube / YouTube Music playlist links (an album on
/// YouTube Music is shared as a playlist link too). Null when it is neither.
PlaylistRef? parsePlaylistLink(String link) {
  final t = link.trim();
  final uri = RegExp(r'^spotify:(playlist|album):([A-Za-z0-9]{10,40})$');
  if (uri.firstMatch(t) case final m?) {
    return PlaylistRef('spotify', m.group(1)!, m.group(2)!);
  }
  final u = Uri.tryParse(t.contains('://') ? t : 'https://$t');
  if (u == null) return null;
  final host = u.host.toLowerCase();
  if (host == 'open.spotify.com' || host == 'play.spotify.com') {
    final seg = u.pathSegments.where((s) => !s.startsWith('intl-')).toList();
    final i = seg.indexWhere((s) => s == 'playlist' || s == 'album');
    if (i >= 0 && i + 1 < seg.length) {
      final id = seg[i + 1];
      if (RegExp(r'^[A-Za-z0-9]{10,40}$').hasMatch(id)) {
        return PlaylistRef('spotify', seg[i], id);
      }
    }
    return null;
  }
  const yt = {
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
  };
  if (yt.contains(host)) {
    final list = u.queryParameters['list'];
    if (list != null && RegExp(r'^[A-Za-z0-9_-]{10,80}$').hasMatch(list)) {
      return PlaylistRef('youtube', 'playlist', list);
    }
    // a single video: a DJ mix whose tracklist is in its description
    final seg = u.pathSegments;
    final v = host == 'youtu.be'
        ? seg.firstOrNull
        : (u.queryParameters['v'] ??
              (seg.length == 2 && (seg[0] == 'live' || seg[0] == 'shorts')
                  ? seg[1]
                  : null));
    if (v != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(v)) {
      return PlaylistRef('youtube', 'mix', v);
    }
  }
  return null;
}

/// Artist and title to look for in the library. Spotify lists artists;
/// YouTube has video titles ("Artist - Title (Official Video)") and, on
/// YouTube Music, a channel named "Artist - Topic" with the bare title.
TracklistLine? lineOf(RemoteTrack t) {
  if (t.artist.isNotEmpty) {
    return TracklistLine(t.artist.split(', ').first.trim(), t.title.trim());
  }
  final parsed = parseTracklist(t.title);
  if (parsed.isNotEmpty) return parsed.first;
  final ch = (t.channel ?? '').replaceFirst(RegExp(r'\s+-\s+Topic$'), '');
  final title = t.title
      .replaceAll(
        RegExp(
          r'\s*[\(\[](official( music)? video|official audio|lyrics?( video)?|audio|visualizer|hd|hq|4k)[\)\]]',
          caseSensitive: false,
        ),
        '',
      )
      .trim();
  if (ch.isEmpty || title.isEmpty) return null;
  return TracklistLine(ch.trim(), title);
}

/// Where to buy or download a missing song legally: store searches.
Map<String, String> storeSearchLinks(TracklistLine l) {
  final q = Uri.encodeQueryComponent('${l.artist} ${l.title}');
  return {
    'Beatport': 'https://www.beatport.com/search?q=$q',
    'Bandcamp': 'https://bandcamp.com/search?q=$q',
    'Traxsource': 'https://www.traxsource.com/search?term=$q',
    'Apple Music / iTunes': 'https://music.apple.com/search?term=$q',
    'Amazon Music': 'https://www.amazon.com/s?k=$q&i=digital-music',
  };
}

class PlaylistException implements Exception {
  PlaylistException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One saved playlist link and how its crates stand.
class PlaylistLinkRow {
  PlaylistLinkRow(Map<String, Object?> r)
    : id = r['id'] as int,
      url = r['url'] as String,
      source = r['source'] as String,
      name = r['name'] as String? ?? 'Playlist',
      crateId = r['crate_id'] as int?,
      seratoCrate = r['serato_crate'] as String?,
      matched = r['matched'] as int,
      missing = r['missing'] as int,
      autoRefresh = r['auto_refresh'] == 1,
      syncedAt = r['synced_at'] as int?,
      lines = [
        for (final x in (jsonDecode(r['lines_json'] as String) as List))
          if (x is List && x.length == 2) TracklistLine('${x[0]}', '${x[1]}'),
      ];
  final int id;
  final String url, source, name;
  final int? crateId, syncedAt;
  final String? seratoCrate;
  final int matched, missing;
  final bool autoRefresh;
  final List<TracklistLine> lines;
}

/// What one import or refresh did.
class PlaylistSync {
  PlaylistSync({
    required this.linkId,
    required this.name,
    required this.total,
    required this.matchedIds,
    required this.missing,
    required this.crateId,
    this.serato,
    this.added = 0,
  });
  final int linkId, total, crateId, added;
  final String name;
  final List<int> matchedIds;
  final List<TracklistLine> missing;

  /// What happened to the Serato crate, in words (null: no Serato library).
  final String? serato;

  String get summary => [
    '“$name”: ${matchedIds.length} of $total song(s) are in your library',
    if (added > 0) '$added new since last time',
    if (missing.isNotEmpty) '${missing.length} missing (store links below)',
    ?serato,
  ].join(' · ');
}

/// Turns Spotify, YouTube and YouTube Music playlists and albums into
/// crates of the songs the DJ owns: a DJ Assistant crate and, when a Serato
/// library is found, a Serato crate under "Playlists". Songs that are not in
/// the library are listed with store links; when they are bought and land in
/// the library, [rematchAll] (run after every scan) adds them to both crates.
///
/// Nothing is downloaded from Spotify or YouTube: only the song list is read.
class PlaylistCrates {
  PlaylistCrates(this.cat, {SeratoLibrary? Function()? serato})
    : _serato = serato ?? (() => null);
  final Catalogue cat;
  final SeratoLibrary? Function() _serato;

  /// The Serato parent crate playlists go in ('' for the top level).
  String get seratoParent =>
      cat.getSetting('playlist_serato_parent') ?? 'Playlists';

  List<PlaylistLinkRow> list() => [
    for (final r in cat.db.select('SELECT * FROM playlist_links ORDER BY id'))
      PlaylistLinkRow(r),
  ];

  PlaylistLinkRow? get(int id) => cat.db
      .select('SELECT * FROM playlist_links WHERE id=?', [id])
      .map(PlaylistLinkRow.new)
      .firstOrNull;

  /// Reads the song list of [link] from its service.
  Future<(PlaylistRef, RemotePlaylist)> fetch(
    String link,
    Online online,
    Secrets secrets,
  ) async {
    final ref = parsePlaylistLink(link);
    if (ref == null) {
      throw PlaylistException(
        'That is not a Spotify playlist or album link, a YouTube / '
        'YouTube Music playlist link, or a YouTube DJ mix.',
      );
    }
    final key = secrets.get(ref.source);
    if (!serviceEnabled(cat, ref.source) || key == null) {
      throw PlaylistException(
        ref.source == 'spotify'
            ? 'Turn on Spotify playlists and add your Spotify app credentials '
                  'first (Discovery → Playlist links).'
            : 'Turn on YouTube playlists and add your YouTube Data API key '
                  'first (Discovery → Playlist links).',
      );
    }
    try {
      if (ref.kind == 'mix') {
        final v = await online.youtubeVideo(key, ref.id);
        final lines = bestMixTracklist(v.description, v.comments);
        if (lines.isEmpty) {
          throw PlaylistException(
            'No tracklist found: the video\'s description and top comments '
            'have no timestamped "0:00 Artist - Title" lines.',
          );
        }
        return (
          ref,
          RemotePlaylist(v.title, [
            for (final l in lines)
              RemoteTrack(title: l.title, artist: l.artist),
          ]),
        );
      }
      final pl = ref.source == 'spotify'
          ? await online.spotifyPlaylist(key, ref.kind, ref.id)
          : await online.youtubePlaylist(key, ref.id);
      return (ref, pl);
    } on OnlineException catch (e) {
      throw PlaylistException(e.message);
    }
  }

  /// Reads [link], matches its songs and makes (or updates) its crates.
  Future<PlaylistSync> importLink(
    String link,
    Online online,
    Secrets secrets, {
    GeminiCloud? gemini,
  }) async {
    final (ref, pl) = await fetch(link, online, secrets);
    final lines = [for (final t in pl.tracks) ?lineOf(t)];
    if (lines.isEmpty) {
      throw PlaylistException(
        '“${pl.name}” has no songs DJ Assistant can read.',
      );
    }
    final now = nowMs();
    final url = '${ref.source}:${ref.kind}:${ref.id}';
    cat.db.execute(
      'INSERT INTO playlist_links (url, source, name, lines_json, added_at) '
      'VALUES (?,?,?,?,?) ON CONFLICT(url) DO UPDATE SET name=excluded.name, '
      'lines_json=excluded.lines_json',
      [
        url,
        ref.source,
        pl.name,
        jsonEncode([
          for (final l in lines) [l.artist, l.title],
        ]),
        now,
      ],
    );
    final id =
        cat.db.select('SELECT id FROM playlist_links WHERE url=?', [
              url,
            ]).first['id']
            as int;
    return rematch(id, gemini: gemini);
  }

  /// Matches a saved playlist's songs again (no request to Spotify or
  /// YouTube) and brings both crates up to date. Tracks the DJ added to the
  /// crate by hand are kept.
  Future<PlaylistSync> rematch(int id, {GeminiCloud? gemini}) async {
    final row = get(id);
    if (row == null) throw PlaylistException('That playlist is not saved.');
    final matches = await matchTracklist(cat, row.lines, gemini: gemini);
    final ids = <int>[];
    final missing = <TracklistLine>[];
    for (final m in matches) {
      // exact artist and title always count (a copy of the song may make
      // two); Gemini's close matches only when it is fairly sure
      if (m.trackId != null && (m.via == 'exact' || m.confidence >= 70)) {
        if (!ids.contains(m.trackId)) ids.add(m.trackId!);
      } else {
        missing.add(m.line);
      }
    }
    final crates = CratesService(cat);
    var crateId = row.crateId;
    if (crateId != null) {
      try {
        crates.get(crateId);
      } on Object {
        crateId = null; // the DJ deleted it: make it again
      }
    }
    if (crateId == null) {
      var name = row.name;
      final taken = {for (final c in crates.list()) c.name.toLowerCase()};
      for (var n = 2; taken.contains(name.toLowerCase()); n++) {
        name = '${row.name} ($n)';
      }
      crateId = crates
          .create(CrateInput(name: name, kind: 'manual', category: 'Playlists'))
          .id;
    }
    final had = {
      for (final r in cat.db.select(
        "SELECT track_id FROM crate_tracks WHERE crate_id=? AND mode='include'",
        [crateId],
      ))
        r['track_id'] as int,
    };
    final fresh = [
      for (final i in ids)
        if (!had.contains(i)) i,
    ];
    if (fresh.isNotEmpty) crates.addTracks(crateId, fresh);

    String? seratoNote;
    var seratoName = row.seratoCrate;
    final serato = _serato();
    if (serato != null && ids.isNotEmpty) {
      seratoName ??= [
        if (seratoParent.trim().isNotEmpty) seratoParent.trim(),
        row.name,
      ].join('%%');
      final paths = [
        for (final i in ids)
          ?cat.db.select('SELECT path FROM tracks WHERE id=?', [
                i,
              ]).firstOrNull?['path']
              as String?,
      ];
      try {
        final (n, other) = serato.save(seratoName, paths);
        seratoNote =
            'Serato crate “${seratoName.replaceAll('%%', ' › ')}” has $n song(s)'
            '${other > 0 ? ' ($other on another drive left out)' : ''}';
      } on Object catch (e) {
        seratoNote = 'Serato crate not updated: $e';
      }
    }
    cat.db.execute(
      'UPDATE playlist_links SET crate_id=?, serato_crate=?, matched=?, '
      'missing=?, synced_at=? WHERE id=?',
      [crateId, seratoName, ids.length, missing.length, nowMs(), id],
    );
    return PlaylistSync(
      linkId: id,
      name: row.name,
      total: row.lines.length,
      matchedIds: ids,
      missing: missing,
      crateId: crateId,
      serato: seratoNote,
      added: row.syncedAt == null ? 0 : fresh.length,
    );
  }

  /// [rematch] for every playlist that still misses songs (after a scan,
  /// newly bought music fills its crates by itself).
  Future<List<PlaylistSync>> rematchAll({GeminiCloud? gemini}) async => [
    for (final r in list())
      if (r.autoRefresh && (r.missing > 0 || r.syncedAt == null))
        await rematch(r.id, gemini: gemini),
  ];

  /// Reads every saved link again from its service (songs added to the
  /// playlist since), then matches. Links that fail are reported, not fatal.
  Future<(List<PlaylistSync>, List<String>)> refreshAll(
    Online online,
    Secrets secrets, {
    GeminiCloud? gemini,
  }) async {
    final done = <PlaylistSync>[];
    final errors = <String>[];
    for (final r in list()) {
      if (!r.autoRefresh) continue;
      final parts = r.url.split(':');
      final link = parts[0] == 'spotify'
          ? 'spotify:${parts[1]}:${parts[2]}'
          : 'https://www.youtube.com/playlist?list=${parts[2]}';
      try {
        done.add(await importLink(link, online, secrets, gemini: gemini));
      } on Object catch (e) {
        errors.add('${r.name}: $e');
      }
    }
    return (done, errors);
  }

  /// Forgets a link; its crates stay.
  void forget(int id) =>
      cat.db.execute('DELETE FROM playlist_links WHERE id=?', [id]);

  void setAutoRefresh(int id, bool on) => cat.db.execute(
    'UPDATE playlist_links SET auto_refresh=? WHERE id=?',
    [on ? 1 : 0, id],
  );
}
