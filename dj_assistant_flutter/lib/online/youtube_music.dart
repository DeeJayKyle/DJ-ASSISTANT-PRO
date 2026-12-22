/// Reading YouTube Music's answers.
///
/// YouTube Music has no official interface for looking songs up. These are
/// the requests its own web page makes (the same ones the ytmusicapi project
/// documents, MIT), so YouTube can change them at any time. Everything that
/// knows their shape is in this file; a shape it does not recognise simply
/// gives no results, and the other tag sources carry on.
library;

import 'dart:convert';

import 'parsers.dart';

const ytMusicApi = 'https://music.youtube.com/youtubei/v1';

/// Search filters, as the page's "Songs" and "Videos" buttons send them.
const ytSongsFilter = 'EgWKAQIIAWoMEA4QChADEAQQCRAF';
const ytVideosFilter = 'EgWKAQIQAWoMEA4QChADEAQQCRAF';

/// The request body every call starts with: YouTube Music's web page, in
/// English.
Map<String, Object?> ytMusicBody(
  DateTime now, [
  Map<String, Object?> more = const {},
]) {
  final d = now.toUtc();
  String two(int n) => '$n'.padLeft(2, '0');
  return {
    'context': {
      'client': {
        'clientName': 'WEB_REMIX',
        'clientVersion': '1.${d.year}${two(d.month)}${two(d.day)}.01.00',
        'hl': 'en',
      },
      'user': <String, Object?>{},
    },
    ...more,
  };
}

/// A song or video YouTube Music lists.
class YtItem {
  const YtItem({
    required this.title,
    required this.artists,
    this.videoId,
    this.videoType,
    this.album,
    this.albumId,
    this.year,
    this.artworkUrl,
  });
  final String title;
  final List<String> artists;
  final String? videoId, videoType, album, albumId, artworkUrl;
  final int? year;

  /// An official release: an art track or an official music video, not
  /// something a listener uploaded.
  bool get official =>
      videoType == 'MUSIC_VIDEO_TYPE_OMV' ||
      videoType == 'MUSIC_VIDEO_TYPE_ATV';

  /// An art track, whose picture is the release cover (a music video's is a
  /// frame of the video).
  bool get artTrack => videoType == 'MUSIC_VIDEO_TYPE_ATV';
}

/// What a video's own page says: its tags, the release year printed on art
/// tracks ("Released on: 2018-07-13") and the year it was published.
class YtVideoInfo {
  const YtVideoInfo({this.tags = const [], this.released, this.published});
  final List<String> tags;
  final int? released, published;
}

int? _year(String? s) {
  final y = s == null || s.length < 4 ? null : int.tryParse(s.substring(0, 4));
  return y != null && y >= 1900 && y <= 2100 ? y : null;
}

/// The biggest picture, asked for at 1000 × 1000 (Google's picture links
/// carry their size at the end).
String? ytArt(Object? thumbnails) {
  String? best;
  var width = -1;
  for (final t in list(thumbnails)) {
    final u = str(at(t, 'url')), w = integer(at(t, 'width')) ?? 0;
    if (u != null && w > width) {
      best = u;
      width = w;
    }
  }
  return best?.replaceFirst(
    RegExp(r'=w\d+-h\d+(-[a-z0-9-]+)?$'),
    '=w1000-h1000-l90-rj',
  );
}

const _rowKey = 'musicResponsiveListItemRenderer';

/// Every song row in a search answer, wherever the page nests it.
void _rows(Object? v, List<Map<Object?, Object?>> out) {
  if (v is Map) {
    if (v[_rowKey] case final Map<Object?, Object?> row) {
      out.add(row);
      return;
    }
    for (final x in v.values) {
      _rows(x, out);
    }
  } else if (v is List) {
    for (final x in v) {
      _rows(x, out);
    }
  }
}

List<Object?> _runs(Object? row, int column) => list(
  at(
    row,
    'flexColumns/$column/musicResponsiveListItemFlexColumnRenderer/text/runs',
  ),
);

final _duration = RegExp(r'^(\d+:)*\d+:\d+$');
final _fourDigits = RegExp(r'^\d{4}$');
final _count = RegExp(r'^[\d.,]+\s?[KMB]?\s+(views|plays)$');
const _kinds = {'song', 'video', 'single', 'album', 'ep'};

/// The songs or videos of a search answer, in YouTube's order.
List<YtItem> parseYtSearch(Object? answer, {int limit = 10}) {
  final rows = <Map<Object?, Object?>>[];
  _rows(at(answer, 'contents'), rows);
  final out = <YtItem>[];
  for (final row in rows) {
    final title = str(at(_runs(row, 0).firstOrNull, 'text'))?.trim();
    if (title == null || title.isEmpty) continue;
    final watch = at(
      row,
      'overlay/musicItemThumbnailOverlayRenderer/content/'
      'musicPlayButtonRenderer/playNavigationEndpoint/watchEndpoint',
    );
    final artists = <String>[];
    String? album, albumId;
    int? year;
    final details = [..._runs(row, 1), ..._runs(row, 2)];
    for (final (i, run) in details.indexed) {
      final text = str(at(run, 'text'))?.trim() ?? '';
      if (text.isEmpty || text == '•' || text == ',' || text == '&') continue;
      final page = str(at(run, 'navigationEndpoint/browseEndpoint/browseId'));
      if (page != null && page.startsWith('MPRE')) {
        album = text;
        albumId = page;
      } else if (page != null) {
        artists.add(text);
      } else if (_fourDigits.hasMatch(text)) {
        year = _year(text);
      } else if (_duration.hasMatch(text) ||
          _count.hasMatch(text) ||
          (i == 0 && _kinds.contains(text.toLowerCase()))) {
        continue;
      } else {
        artists.add(text); // an artist without a page of their own
      }
    }
    out.add(
      YtItem(
        title: title,
        artists: artists,
        videoId:
            str(at(watch, 'videoId')) ??
            str(at(row, 'playlistItemData/videoId')),
        videoType: str(
          at(
            watch,
            'watchEndpointMusicSupportedConfigs/watchEndpointMusicConfig/'
            'musicVideoType',
          ),
        ),
        album: album,
        albumId: albumId,
        year: year,
        artworkUrl: ytArt(
          at(row, 'thumbnail/musicThumbnailRenderer/thumbnail/thumbnails'),
        ),
      ),
    );
    if (out.length >= limit) break;
  }
  return out;
}

/// The year in an album page's heading ("Album • 2018").
int? parseYtAlbumYear(Object? answer) {
  int? found;
  void look(Object? v, bool heading) {
    if (found != null) return;
    if (v is Map) {
      if (heading && v['subtitle'] is Map) {
        for (final r in list(at(v['subtitle'], 'runs'))) {
          final t = str(at(r, 'text'))?.trim() ?? '';
          if (_fourDigits.hasMatch(t)) {
            found = _year(t);
            if (found != null) return;
          }
        }
      }
      v.forEach(
        (k, x) => look(
          x,
          k == 'musicResponsiveHeaderRenderer' ||
              k == 'musicDetailHeaderRenderer',
        ),
      );
    } else if (v is List) {
      for (final x in v) {
        look(x, false);
      }
    }
  }

  look(answer, false);
  return found;
}

/// A video page's tags and dates.
YtVideoInfo parseYtVideo(Object? answer) {
  final details = at(answer, 'videoDetails');
  final page = at(answer, 'microformat/microformatDataRenderer');
  final description =
      str(at(details, 'shortDescription')) ??
      str(at(page, 'description')) ??
      '';
  return YtVideoInfo(
    tags: [
      for (final t in [
        ...list(at(page, 'tags')),
        ...list(at(details, 'keywords')),
      ])
        ?str(t),
    ].take(40).toList(),
    released: _year(
      RegExp(r'Released on:\s*(\d{4})').firstMatch(description)?[1],
    ),
    published: _year(
      str(at(page, 'publishDate')) ?? str(at(page, 'uploadDate')),
    ),
  );
}

/// What Google Search (through Gemini) says about a track.
class GoogleTrack {
  const GoogleTrack({
    required this.title,
    required this.artist,
    this.genre,
    this.year,
    this.album,
    this.artistGenre = false,
  });
  final String title, artist;
  final String? genre, album;
  final int? year;

  /// The genre is what the artist usually makes, because no page names one
  /// for this track. Good for an empty genre, not for replacing one.
  final bool artistGenre;
}

/// The question Gemini answers from a live Google search (ported from
/// CrateMate, MIT).
String googleTrackPrompt(String artist, String title, List<String> genres) =>
    '''
Search Google for this music track and report its details.
Artist: ${artist.isEmpty ? '(unknown)' : artist}
Title: $title

Reply with only a JSON object, no other text:
{"found": true, "artist": "...", "title": "...", "album": "...", "genre": "...", "year": "YYYY"}

- artist and title: as officially released (spelling and capitalisation); the title without remix or mix info.
- genre: the track's main genre as listed by its label, Beatport or Discogs. Use one of these when one fits: ${genres.join(', ')}.
- year: the year the track was first released (not a re-release, compilation or upload date).
- album: the album, EP or single it was first released on (not a compilation or DJ mix); "" when the results don't say.
- If the search results don't clearly identify this exact track, reply {"found": false}. Never guess.
''';

/// The second, thorough question, for tracks the first round left with a
/// tag missing.
String googleDeepPrompt(
  String artist,
  String title,
  String fileName,
  List<String> genres,
) =>
    '''
Find this music track with Google. A first search did not settle it, so be thorough: run several searches before you answer.
Artist: ${artist.isEmpty ? '(unknown)' : artist}
Title: $title
File name: $fileName

Try, one after the other: the artist and title together; the title with likely spelling corrections; the title without remix, feat. or mix info; the file name without track numbers, BPM, key and web addresses; and the track on Beatport, Discogs, Spotify, Apple Music, Bandcamp, SoundCloud, Traxsource, Shazam and Wikipedia.

Reply with only a JSON object, no other text:
{"found": true, "artist": "...", "title": "...", "album": "...", "genre": "...", "genre_from": "track", "year": "YYYY"}

- artist and title: as officially released; the title without remix or mix info. It must be the same song as above, not another song by the artist.
- album: the album, EP or single it was first released on; "" when no page says.
- genre: use one of these when one fits: ${genres.join(', ')}. When no page gives a genre for this track, use the genre the artist is known for and set "genre_from" to "artist".
- year: the year the track was first released; "" when no page says. Never guess a year.
- Reply {"found": false} only when no search finds this song.
''';

/// Gemini's answer to [googleTrackPrompt]. Null unless it named the track
/// *and* the answer came from an actual Google search.
GoogleTrack? parseGoogleTrack(Object? answer) {
  final c = at(answer, 'candidates/0');
  final searched =
      list(at(c, 'groundingMetadata/groundingChunks')).isNotEmpty ||
      list(at(c, 'groundingMetadata/webSearchQueries')).isNotEmpty;
  if (!searched) return null;
  final text = [
    for (final p in list(at(c, 'content/parts')))
      if (at(p, 'thought') != true) ?str(at(p, 'text')),
  ].join();
  final from = text.indexOf('{'), to = text.lastIndexOf('}');
  if (from < 0 || to <= from) return null;
  final Object? j;
  try {
    j = jsonDecode(text.substring(from, to + 1));
  } on FormatException {
    return null;
  }
  String s(String k) => '${at(j, k) ?? ''}'.trim();
  if (at(j, 'found') != true || s('title').isEmpty) return null;
  return GoogleTrack(
    title: s('title'),
    artist: s('artist'),
    genre: s('genre').isEmpty ? null : s('genre'),
    year: _year(s('year')),
    album: s('album').isEmpty ? null : s('album'),
    artistGenre: s('genre_from').toLowerCase() == 'artist',
  );
}
