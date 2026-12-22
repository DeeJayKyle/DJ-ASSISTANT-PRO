/// Optional online services.
///
/// Nothing in DJ Assistant talks to the internet except an [Online]
/// implementation, and the services only call it after the DJ switched the
/// matching service on in Settings. Tests use fakes.
library;

import 'dart:typed_data';

import 'youtube_music.dart';

class OnlineException implements Exception {
  OnlineException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The service will not answer anything more this run: over its quota, or it
/// refuses the key.
class SourceDownException extends OnlineException {
  SourceDownException(super.message);
}

/// Everything DJ Assistant asks the metadata services. Each method throws
/// [OnlineException] with a plain-language message on failure. Gemini has
/// its own client (lib/services/cloud/gemini_cloud_service.dart).
abstract class Online {
  Never _na(String what) =>
      throw OnlineException('$what are not available in this build');

  /// Songs YouTube Music finds for [query] (no key).
  Future<List<YtItem>> ytmusicSongs(String query) async =>
      _na('YouTube Music lookups');

  /// The release year of a YouTube Music album page.
  Future<int?> ytmusicAlbumYear(String albumId) async =>
      _na('YouTube Music lookups');

  /// Videos YouTube finds for [query] (no key).
  Future<List<YtItem>> ytmusicVideos(String query) async =>
      _na('YouTube lookups');

  /// A video's tags and dates.
  Future<YtVideoInfo> ytmusicVideo(String videoId) async =>
      _na('YouTube lookups');

  /// What a live Google search says about a track, read by Gemini. Null when
  /// the search does not clearly find it. With [fileName] it searches again
  /// more thoroughly, several ways.
  Future<GoogleTrack?> googleTrack(
    String apiKey,
    String artist,
    String title, {
    String? fileName,
  }) async => _na('Google searches');

  /// The bytes at [url] (cover images), at most [maxBytes].
  Future<Uint8List> fetchBytes(String url, {int maxBytes = 4 << 20}) async =>
      _na('downloads');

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
    'google_search',
    'Google Search (AI)',
    'Genre, year, album and the official spelling of artist and title, '
        'from a live Google search that Gemini reads. Whatever YouTube '
        'cannot fix is searched on Google a second time, more thoroughly.',
    'The artist and title text of tracks being looked up, and the file '
        'name (without its folder) when a second, thorough search is needed. '
        'Never audio or listening history. Uses your Gemini API key; Google counts '
        'each search against its quota and may charge for searches beyond the '
        'free ones.',
  ),
  ServiceInfo(
    'ytmusic',
    'YouTube Music',
    'Album, year, cover art and the official spelling of artist and title '
        '(no key needed). It has no genres.',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history.',
  ),
  ServiceInfo(
    'ytvideos',
    'YouTube videos',
    'Genre from the tags of a track\'s videos, its year, and cover art (no '
        'key needed).',
    'The artist and title text of tracks being looked up. Never audio, file paths or listening history.',
  ),
  ServiceInfo(
    'gemini',
    'Google Gemini',
    'Energy, mood and cue points heard in a 25-second snippet '
        '(gemini-3.8-flash); sound-alike vectors for duplicates and crate '
        'suggestions (gemini-embedding-2); reading messy file names; and the '
        'Assistant.',
    'A 25-second mono 64 kbps snippet of each track analysed, its file name, '
        'artist, title and genre. Needs your own Gemini API key '
        '(aistudio.google.com → Get API key), kept in Windows Credential '
        'Manager.',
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
/// The [ServiceInfo] of a service.
ServiceInfo? serviceInfo(String id) =>
    onlineServices.where((s) => s.id == id).firstOrNull;

const keyedServices = {'gemini', 'spotify', 'youtube'};

/// Services DJ Assistant used up to 3.1. Their switches and saved keys are
/// deleted when a library is opened (see `forgetRetiredServices`).
const retiredServices = [
  'musicbrainz',
  'deezer',
  'catalogs',
  'getsongbpm',
  'lastfm',
  'itunes',
  'discogs',
];
