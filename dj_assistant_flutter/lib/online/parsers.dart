/// Small helpers for reading the online services' JSON answers.
library;

Object? at(Object? v, String path) {
  Object? cur = v;
  for (final p in path.split('/').where((s) => s.isNotEmpty)) {
    if (cur is Map) {
      cur = cur[p];
    } else if (cur is List) {
      final i = int.tryParse(p);
      cur = (i != null && i >= 0 && i < cur.length) ? cur[i] : null;
    } else {
      return null;
    }
  }
  return cur;
}

String? str(Object? v) => v is String ? v : null;
int? integer(Object? v) => v is int
    ? v
    : (v is double && v == v.truncateToDouble() ? v.toInt() : null);
double? number(Object? v) => v is num ? v.toDouble() : null;
List<Object?> list(Object? v) => v is List ? v : const [];
