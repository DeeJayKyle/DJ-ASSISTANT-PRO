import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dj_assistant/core/catalogue.dart';
import 'package:dj_assistant/core/roots.dart';
import 'package:dj_assistant/core/safe_write.dart';
import 'package:dj_assistant/core/scanner.dart';
import 'package:dj_assistant/core/tag_writer.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/services/cloud/cloud_crew.dart' show fillFromNames;
import 'package:dj_assistant/services/cloud/cover_art.dart';
import 'package:dj_assistant/services/cloud/online_metadata_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'scanner_test.dart' show copyLibrary;

/// A JPEG-shaped image (markers only) of [w]×[h], padded to [size] bytes.
Uint8List fakeJpeg(int w, int h, {int size = 4000}) {
  final b = BytesBuilder()
    ..add([0xFF, 0xD8])
    ..add([0xFF, 0xE0, 0, 16, ...ascii.encode('JFIF'), 0, 1, 1, 0, 0, 1, 0, 1])
    ..add([0, 0])
    ..add([0xFF, 0xC0, 0, 17, 8, h >> 8, h & 255, w >> 8, w & 255, 3])
    ..add(List.filled(9, 1));
  b.add(List.filled(size - b.length - 2, 0x55));
  b.add([0xFF, 0xD9]);
  return b.takeBytes();
}

/// Serves a cover for one link and counts requests.
class FakeCovers extends Online {
  FakeCovers(this.images);
  final Map<String, Uint8List> images;
  final asked = <String>[];
  @override
  Future<Uint8List> fetchBytes(String url, {int maxBytes = 4 << 20}) async {
    asked.add(url);
    final b = images[url];
    if (b == null) throw Exception('404');
    return b;
  }
}

void main() {
  group('images', () {
    test('type and size of JPEG and PNG', () {
      final j = fakeJpeg(600, 500);
      expect(imageMime(j), 'image/jpeg');
      expect(imageSize(j), (600, 500));
      final png = Uint8List(40)
        ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10])
        ..setAll(16, [0, 0, 3, 232, 0, 0, 3, 232]);
      expect(imageMime(png), 'image/png');
      expect(imageSize(png), (1000, 1000));
      expect(imageMime(ascii.encode('<html>')), isNull);
    });

    test('tiny or non-image downloads are not used', () {
      expect(usableCover(fakeJpeg(600, 600)), isTrue);
      expect(usableCover(fakeJpeg(100, 100)), isFalse);
      expect(usableCover(Uint8List.fromList(List.filled(5000, 60))), isFalse);
    });

    test('the track\'s own album first, then Deezer, Apple, Discogs', () {
      const c = [
        MetadataCandidate(
          provider: 'discogs',
          title: 't',
          artist: 'a',
          album: 'Single',
          artworkUrl: 'https://discogs/x.jpg',
        ),
        MetadataCandidate(
          provider: 'itunes',
          title: 't',
          artist: 'a',
          album: 'The Album',
          artworkUrl: 'https://apple/x.jpg',
        ),
        MetadataCandidate(
          provider: 'deezer',
          title: 't',
          artist: 'a',
          album: 'Single',
          artworkUrl: 'https://deezer/x.jpg',
        ),
        MetadataCandidate(
          provider: 'deezer',
          title: 't',
          artist: 'a',
          artworkUrl: 'http://insecure/x.jpg',
        ),
      ];
      expect(coverUrls(c, 'The Album'), [
        'https://apple/x.jpg',
        'https://deezer/x.jpg',
        'https://discogs/x.jpg',
      ]);
      expect(coverUrls(c, null).first, 'https://deezer/x.jpg');
    });
  });

  group('embedding', () {
    late Directory music;
    setUp(() => music = copyLibrary());
    tearDown(() => music.parent.deleteSync(recursive: true));

    for (final (rel, kind) in [
      ('Afrobeats/Lagos Lights - Sunrise Groove.mp3', 'mp3'),
      ('Lossless/Low Tide.flac', 'flac'),
      ('House/Neon Steps.m4a', 'm4a'),
    ]) {
      test('$kind: added, audio and every other tag kept, never replaced', () {
        final path = p.join(music.path, rel);
        expect(hasArtwork(path, kind), isFalse);
        final audio = audioHash(path, kind);
        final untouched = untouchedTags(path, kind, const ['artwork']);
        final tags = readWritableTags(path, kind);
        addArtworkInPlace(path, kind, fakeJpeg(600, 600));
        expect(hasArtwork(path, kind), isTrue);
        expect(audioHash(path, kind), audio);
        expect(untouchedTags(path, kind, const ['artwork']), untouched);
        expect(readWritableTags(path, kind), tags);
        // a second cover is never added on top
        final once = File(path).readAsBytesSync();
        addArtworkInPlace(path, kind, fakeJpeg(800, 800));
        expect(File(path).readAsBytesSync(), once);
      });
    }

    test('anything but an image is refused', () {
      final path = p.join(music.path, 'Lossless/Low Tide.flac');
      expect(
        () => addArtworkInPlace(path, 'flac', ascii.encode('<html>')),
        throwsA(isA<TagWriteException>()),
      );
    });
  });

  group('the cover-art step', () {
    late Directory music;
    late Catalogue cat;
    late String dataDir;

    setUp(() async {
      music = copyLibrary();
      dataDir = p.join(music.parent.path, 'data');
      cat = Catalogue.open(p.join(music.parent.path, 'catalogue.sqlite3'));
      RootsService(cat).add(music.path);
      await runScan(cat);
      fillFromNames(cat, [
        for (final r in cat.db.select('SELECT id FROM tracks')) r['id'] as int,
      ]);
    });

    tearDown(() {
      cat.close();
      music.parent.deleteSync(recursive: true);
    });

    int idOf(String name) =>
        cat.db.select('SELECT id FROM tracks WHERE path LIKE ?', [
              '%$name',
            ]).first['id']
            as int;

    test('embeds the cached cover, verified, logged and undoable', () async {
      final id = idOf('Lagos Lights - Sunrise Groove.mp3');
      final r = cat.db.select(
        'SELECT path, artist, title FROM tracks WHERE id=?',
        [id],
      ).first;
      LookupCache(cat).put(
        LookupCache.keyOf(r['artist'] as String, r['title'] as String),
        'deezer',
        const [
          MetadataCandidate(
            provider: 'deezer',
            title: 'Sunrise Groove',
            artist: 'Lagos Lights',
            artworkUrl: 'https://covers/one.jpg',
          ),
        ],
      );
      final online = FakeCovers({'https://covers/one.jpg': fakeJpeg(600, 600)});
      final writer = SafeWriteService(cat, dataDir);
      final due = coverArtDue(cat);
      expect(due, contains(id));
      final res = await addMissingCovers(cat, online, writer, due);
      // the copies of the same song (same artist and title) get it too
      expect(res.added, greaterThan(1));
      expect(online.asked, hasLength(1)); // downloaded once
      expect(res.failed, 0);
      expect(hasArtwork(r['path'] as String, 'mp3'), isTrue);
      // checked once: not due again
      expect(coverArtDue(cat), isNot(contains(id)));
      expect(coverArtDue(cat), isEmpty);
      // logged as a tag write with a backup, and rolled back exactly
      final log = cat.db.select(
        "SELECT id, changes_json FROM change_log WHERE track_id=? AND status='done'",
        [id],
      ).single;
      expect(jsonDecode(log['changes_json'] as String), contains('artwork'));
      writer.rollback(log['id'] as int);
      expect(hasArtwork(r['path'] as String, 'mp3'), isFalse);
    });

    test('nothing is written with file writing off', () async {
      cat
        ..setSetting('sync_to_files', '0')
        ..setSetting('allow_file_changes', '0');
      final res = await addMissingCovers(
        cat,
        FakeCovers({}),
        SafeWriteService(cat, dataDir),
        coverArtDue(cat),
      );
      expect(res.added + res.notFound + res.failed, 0);
    });
  });
}
