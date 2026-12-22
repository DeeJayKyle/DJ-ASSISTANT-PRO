/// File names for the library: "Artist - Title (Mix).ext", safe on Windows.
/// Ported from CrateMate (MIT).
library;

import 'package:path/path.dart' as p;
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// Longest single name, leaving room for folders and the extension.
const _maxName = 150;

/// Windows' classic limit is 260 characters for a full path.
const _maxPath = 240;

final _reserved = RegExp(
  r'^(con|prn|aux|nul|com\d|lpt\d)$',
  caseSensitive: false,
);

/// [s] without what Windows, macOS or Linux can't hold in a name. A slash
/// (common between artists) becomes a comma.
String safeFileName(String s) {
  var out = unorm
      .nfc(s)
      .replaceAll('/', ', ')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'[<>:"|?*\\]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (out.length > _maxName) out = out.substring(0, _maxName);
  return out.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
}

/// [safeFileName] for a folder; device names like CON get a "_" in front.
String safeFolderName(String s) {
  final out = safeFileName(s);
  if (out.isEmpty) return '_';
  return _reserved.hasMatch(out.split('.').first.trim()) ? '_$out' : out;
}

/// "Artist - Title.ext" ([title] holds the mix); just the title when the
/// artist is unknown. Shortened when the whole path in [dir] would be too
/// long for Windows. Null without a title.
String? libraryFileName(
  String artist,
  String title,
  String ext, {
  String dir = '',
}) {
  final a = safeFileName(artist);
  var t = safeFileName(title);
  if (t.isEmpty) return null;
  String build() {
    final name = a.isEmpty ? t : '$a - $t';
    return '${_reserved.hasMatch(name) ? '_' : ''}$name$ext';
  }

  final over = p.join(dir, build()).length - _maxPath;
  if (over > 0 && t.length > 20) {
    t = t
        .substring(0, (t.length - over).clamp(20, t.length))
        .replaceAll(RegExp(r'[. ]+$'), '');
  }
  return build();
}
