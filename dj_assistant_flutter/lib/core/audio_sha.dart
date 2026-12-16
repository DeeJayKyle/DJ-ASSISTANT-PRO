import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'tag_writer.dart';

/// SHA-256 of a file's audio data: the tags are left out for MP3, FLAC and
/// M4A, so writing a tag (or renaming the file) keeps the hash, and the
/// cloud analysis cached under it is reused with no API call. Other formats
/// hash the whole file. Returns null when the file can't be read.
String? audioSha256(String path) {
  final Uint8List b;
  try {
    b = File(path).readAsBytesSync();
  } on FileSystemException {
    return null;
  }
  return audioSha256Of(b, writableKind(path));
}

/// [audioSha256] of bytes already read; [kind] as [writableKind] gives it.
String audioSha256Of(Uint8List b, String? kind) {
  (int, int)? region;
  if (kind != null) {
    try {
      region = audioRegion(b, kind);
    } on Object {
      region = null; // damaged tags: hash the whole file
    }
  }
  final (start, end) = region ?? (0, b.length);
  return sha256.convert(Uint8List.sublistView(b, start, end)).toString();
}
