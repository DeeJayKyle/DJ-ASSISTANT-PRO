/// Optional online services.
///
/// Nothing in DJ Assistant talks to the internet except an [Online]
/// implementation, and the services only call it after the DJ switched the
/// matching service on in Settings. Tests use fakes.
library;

import 'dart:typed_data';

class OnlineException implements Exception {
  OnlineException(this.message);
  final String message;
  @override
  String toString() => message;
}

class MbRecording {
  MbRecording({
    required this.mbid,
    required this.title,
    required this.artist,
    required this.score,
    this.firstReleaseDate,
    this.releaseTitle,
    this.label,
    this.tags = const [],
    this.isrcs = const [],
    this.lengthMs,
    this.disambiguation,
  });
  final String mbid, title, artist;
  final double score;
  final String? firstReleaseDate, releaseTitle, label, disambiguation;
  final List<String> tags, isrcs;
  final int? lengthMs;
}

/// A track found in a public music catalogue (Deezer, GetSongBPM, Last.fm).
class CatalogMatch {
  CatalogMatch({
    required this.source,
    required this.title,
    required this.artist,
    this.album,
    this.durationMs,
    this.bpm,
    this.releaseDate,
    this.genres = const [],
    this.label,
    this.isrc,
    this.key,
    this.artworkUrl,
  });
  final String source, title, artist;
  String? album, releaseDate, label, isrc;

  /// A cover image of the release (Deezer, iTunes, Discogs), when known.
  String? artworkUrl;

  /// Musical key in any notation ("Am", "8A", "1m").
  String? key;
  int? durationMs;
  double? bpm;
  List<String> genres;
}

/// Everything DJ Assistant asks the metadata services. Each method throws
/// [OnlineException] with a plain-language message on failure. Gemini has
/// its own client (lib/services/cloud/gemini_cloud_service.dart).
abstract class Online {
  Never _na(String what) =>
      throw OnlineException('$what are not available in this build');

  Future<List<MbRecording>> musicbrainzRecordings(
    String artist,
    String title,
  ) async => _na('online services');

  /// The free Deezer catalogue (no key).
  Future<List<CatalogMatch>> deezerLookup(String artist, String title) async =>
      _na('music catalogue lookups');

  /// Apple's iTunes catalogue (no key): canonical title and artist, album,
  /// year, genre and a cover image. Ideas from CrateMate (MIT).
  Future<List<CatalogMatch>> itunesLookup(String artist, String title) async =>
      _na('iTunes lookups');

  /// Discogs (free personal token): release, year, label, genre and style
  /// (the detailed electronic sub-genres) and a cover image.
  Future<List<CatalogMatch>> discogsLookup(
    String token,
    String artist,
    String title,
  ) async => _na('Discogs lookups');

  /// The bytes at [url] (cover images), at most [maxBytes].
  Future<Uint8List> fetchBytes(String url, {int maxBytes = 4 << 20}) async =>
      _na('downloads');

  /// GetSongBPM (free key): tempo and key.
  Future<List<CatalogMatch>> getSongBpmLookup(
    String apiKey,
    String artist,
    String title,
  ) async => _na('GetSongBPM lookups');

  /// Last.fm (free key): community genre and mood tags.
  Future<CatalogMatch?> lastfmTrack(
    String apiKey,
    String artist,
    String title,
  ) async => _na('Last.fm lookups');

  /// Last.fm similar tracks: (artist, title, match 0–1).
  Future<List<(String, String, double)>> lastfmSimilar(
    String apiKey,
    String artist,
    String title,
  ) async => _na('Last.fm lookups');

  /// A Spotify playlist's or album's name and tracks ([kind] 'playlist' or
  /// 'album'), with app credentials "client id:client secret".
  Future<RemotePlaylist> spotifyPlaylist(
    String credentials,
    String kind,
    String id,
  ) async => _na('Spotify playlists');

  /// A YouTube (or YouTube Music) playlist's name and videos.
  Future<RemotePlaylist> youtubePlaylist(String apiKey, String id) async =>
      _na('YouTube playlists');

  /// A YouTube video's title, description and most relevant comments (for
  /// a DJ mix's tracklist).
  Future<RemoteVideo> youtubeVideo(String apiKey, String id) async =>
      _na('YouTube videos');

  /// Downloads [url] into [dest], resuming what is there. [progress] gets the
  /// bytes in the file and returns false to stop.
  Future<void> download(
    String url,
    String dest,
    bool Function(int bytes) progress,
  ) async => _na('downloads');
}

/// One song of a streaming playlist, as the service lists it.
class RemoteTrack {
  const RemoteTrack({
    required this.title,
    this.artist = '',
    this.album,
    this.durationMs,
    this.isrc,
    this.channel,
  });
  final String title, artist;
  final String? album, isrc;
  final int? durationMs;

  /// YouTube: the uploading channel ("Artist - Topic" on YouTube Music).
  final String? channel;
}

/// A playlist or album read from Spotify or YouTube (names only: no audio).
class RemoteVideo {
  const RemoteVideo(this.title, this.description, [this.comments = const []]);
  final String title, description;
  final List<String> comments;
}

class RemotePlaylist {
  const RemotePlaylist(this.name, this.tracks);
  final String name;
  final List<RemoteTrack> tracks;
}

/// Used when no online implementation is installed.
class NoOnline extends Online {}

/// Credential storage. Secrets never go back to the UI; it can only ask whether
/// one is set.
abstract class Secrets {
  String? get(String service);
  void set(String service, String value);
  void delete(String service);
}

class MemorySecrets implements Secrets {
  final _m = <String, String>{};
  @override
  String? get(String service) => _m[service];
  @override
  void set(String service, String value) => _m[service] = value;
  @override
  void delete(String service) => _m.remove(service);
}

class ServiceInfo {
  const ServiceInfo(this.id, this.name, this.gives, this.sends);
  final String id, name, gives, sends;
}

/// Every online service, what it gives and exactly what it sends (shown in
/// Settings and on the Analyse page next to its switch). All are off until
/// the DJ turns them on; nothing is sent before that.
const onlineServices = <ServiceInfo>[
  ServiceInfo(
    'gemini',
    'Google Gemini',
    'BPM, key, energy, genre, mood and cue points heard in a 25-second snippet '
        '(gemini-3.8-flash); standardised title, artist, version, album, year and '
        'label; sound-alike vectors for duplicates and crate suggestions '
        '(gemini-embedding-2); and the Assistant.',
    'A 25-second mono 64 kbps snippet of each track analysed, its file and '
        'folder name, its current tags and what the other services found. Needs '
        'your own Gemini API key (aistudio.google.com → Get API key), kept in '
        'Windows Credential Manager.',
  ),
  ServiceInfo(
    'musicbrainz',
    'MusicBrainz',
    'Original release year, album and label, plus community genre tags.',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history.',
  ),
  ServiceInfo(
    'deezer',
    'Deezer',
    'Album, release date, label, genre and sometimes BPM from the free Deezer catalogue (no key needed).',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history.',
  ),
  ServiceInfo(
    'getsongbpm',
    'GetSongBPM',
    'BPM and musical key (with Camelot) from GetSongBPM.com.',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history. Needs a free GetSongBPM API key (getsongbpm.com/api).',
  ),
  ServiceInfo(
    'lastfm',
    'Last.fm',
    'Community genre and mood tags, and similar tracks for Discovery.',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history. Needs a free Last.fm API key (last.fm/api/account/create).',
  ),
  ServiceInfo(
    'itunes',
    'Apple iTunes catalogue',
    'The official spelling of title and artist, album, year, genre and a cover '
        'image from Apple\'s catalogue (no key needed).',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history.',
  ),
  ServiceInfo(
    'discogs',
    'Discogs',
    'Release, year, label, genre and style (detailed electronic sub-genres) '
        'and a cover image from Discogs.',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history. Needs a free Discogs personal access token (discogs.com → Settings → Developers).',
  ),
  ServiceInfo(
    'spotify',
    'Spotify playlists',
    'Reads the song list of a Spotify playlist or album link you paste, so '
        'DJ Assistant can make a crate of the songs you own.',
    'The playlist or album ID from the link, with your own Spotify app '
        'credentials (developer.spotify.com → Create app; paste '
        '"Client ID:Client secret"), kept in Windows Credential Manager. '
        'Nothing about your library is sent.',
  ),
  ServiceInfo(
    'youtube',
    'YouTube playlists',
    'Reads the video titles of a YouTube or YouTube Music playlist link you '
        'paste, so DJ Assistant can make a crate of the songs you own.',
    'The playlist ID from the link, with your own YouTube Data API key '
        '(console.cloud.google.com → YouTube Data API v3 → Credentials), kept in '
        'Windows Credential Manager. Nothing about your library is sent.',
  ),
  ServiceInfo(
    'updates',
    'App updates',
    'Checks GitHub for a newer DJ Assistant and installs it when you agree.',
    'Your app version and Windows platform, sent to GitHub when checking.',
  ),
];

/// Services that need a key, and the credential each is saved under.
const keyedServices = {
  'gemini',
  'discogs',
  'getsongbpm',
  'lastfm',
  'spotify',
  'youtube',
};
