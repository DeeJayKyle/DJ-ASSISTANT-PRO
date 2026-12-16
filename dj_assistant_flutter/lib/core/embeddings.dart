import 'dart:math' as math;
import 'dart:typed_data';

import 'catalogue.dart';

/// [v] scaled to length 1 (a copy). A zero vector stays zero.
Float32List normalized(List<double> v) {
  var s = 0.0;
  for (final x in v) {
    s += x * x;
  }
  final n = math.sqrt(s);
  final out = Float32List(v.length);
  if (n == 0) return out;
  for (var i = 0; i < v.length; i++) {
    out[i] = v[i] / n;
  }
  return out;
}

/// A vector as little-endian float32 bytes (the `vector_blob` format).
Uint8List encodeVector(Float32List v) {
  final b = ByteData(v.length * 4);
  for (var i = 0; i < v.length; i++) {
    b.setFloat32(i * 4, v[i], Endian.little);
  }
  return b.buffer.asUint8List();
}

Float32List decodeVector(Uint8List bytes) {
  final b = ByteData.sublistView(bytes);
  final out = Float32List(bytes.length ~/ 4);
  for (var i = 0; i < out.length; i++) {
    out[i] = b.getFloat32(i * 4, Endian.little);
  }
  return out;
}

/// Cosine similarity of two vectors (−1…1; 0 when either is zero or they
/// differ in length).
double cosine(Float32List a, Float32List b) {
  if (a.length != b.length || a.isEmpty) return 0;
  var dot = 0.0, na = 0.0, nb = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  if (na == 0 || nb == 0) return 0;
  return dot / math.sqrt(na * nb);
}

/// Similarity at or above which two tracks count as the same recording.
const duplicateThreshold = 0.96;

/// One track's vector, in memory.
class TrackVector {
  const TrackVector(this.trackId, this.uid, this.vector);
  final int trackId;
  final String uid;
  final Float32List vector;
}

/// A pair of acoustically near-identical tracks.
class DuplicatePair {
  const DuplicatePair(this.a, this.b, this.similarity);
  final int a, b;
  final double similarity;
}

/// Gemini Embedding vectors per track (`track_embeddings`, keyed by the
/// track's stable uid), searched in memory: a library of 20,000 tracks at
/// 768 dimensions is about 60 MB of floats, and a full duplicate sweep is
/// a few seconds of plain Dart.
class EmbeddingStore {
  EmbeddingStore(this.cat);
  final Catalogue cat;

  void put(int trackId, String sha, String model, Float32List v) {
    final uid = cat.db.select('SELECT uid FROM tracks WHERE id=?', [trackId]);
    if (uid.isEmpty) return;
    cat.db.execute(
      'INSERT OR REPLACE INTO track_embeddings (track_id, audio_sha256, embedding_model, vector_blob, updated_at) '
      'VALUES (?,?,?,?,?)',
      [uid.first['uid'], sha, model, encodeVector(v), nowMs()],
    );
  }

  /// A vector stored for the same audio under another track (a copy of the
  /// file), so it can be reused with no API call.
  Float32List? bySha(String sha, String model) {
    final r = cat.db.select(
      'SELECT vector_blob FROM track_embeddings WHERE audio_sha256=? AND embedding_model=? LIMIT 1',
      [sha, model],
    );
    return r.isEmpty ? null : decodeVector(r.first['vector_blob'] as Uint8List);
  }

  bool has(int trackId) => cat.db.select(
    'SELECT 1 FROM track_embeddings e JOIN tracks t ON t.uid=e.track_id '
    'WHERE t.id=? AND e.audio_sha256 IS t.audio_sha256',
    [trackId],
  ).isNotEmpty;

  int get count =>
      cat.db.select('SELECT COUNT(*) AS n FROM track_embeddings').first['n']
          as int;

  /// Every present track's vector.
  List<TrackVector> all() => [
    for (final r in cat.db.select(
      'SELECT t.id, t.uid, e.vector_blob FROM track_embeddings e '
      "JOIN tracks t ON t.uid=e.track_id WHERE t.presence='present' ORDER BY t.id",
    ))
      TrackVector(
        r['id'] as int,
        r['uid'] as String,
        decodeVector(r['vector_blob'] as Uint8List),
      ),
  ];

  /// Pairs of tracks that sound the same (similarity ≥ [threshold]), most
  /// similar first.
  List<DuplicatePair> duplicates({double threshold = duplicateThreshold}) =>
      findDuplicates(all(), threshold: threshold);

  /// Tracks outside [crate] that sound most like it: ranked by similarity
  /// to the crate's average vector.
  List<(int, double)> fitsCrate(List<int> crate, {int limit = 25}) =>
      rankByCentroid(all(), crate, limit: limit);
}

/// Every pair in [vs] with cosine ≥ [threshold], most similar first.
List<DuplicatePair> findDuplicates(
  List<TrackVector> vs, {
  double threshold = duplicateThreshold,
}) {
  // Vectors are stored normalised, so the dot product is the cosine;
  // normalise again in case an older row is not.
  final n = [for (final v in vs) normalized(v.vector)];
  final out = <DuplicatePair>[];
  for (var i = 0; i < vs.length; i++) {
    final a = n[i];
    for (var j = i + 1; j < vs.length; j++) {
      final b = n[j];
      if (a.length != b.length) continue;
      var dot = 0.0;
      for (var k = 0; k < a.length; k++) {
        dot += a[k] * b[k];
      }
      if (dot >= threshold) {
        out.add(DuplicatePair(vs[i].trackId, vs[j].trackId, dot));
      }
    }
  }
  out.sort((x, y) => y.similarity.compareTo(x.similarity));
  return out;
}

/// Tracks of [vs] not in [members], ranked by cosine to the members'
/// average vector.
List<(int, double)> rankByCentroid(
  List<TrackVector> vs,
  List<int> members, {
  int limit = 25,
}) {
  final inCrate = members.toSet();
  final mine = [
    for (final v in vs)
      if (inCrate.contains(v.trackId)) normalized(v.vector),
  ];
  if (mine.isEmpty) return const [];
  final dim = mine.first.length;
  final c = List<double>.filled(dim, 0);
  for (final v in mine) {
    if (v.length != dim) continue;
    for (var i = 0; i < dim; i++) {
      c[i] += v[i];
    }
  }
  final centroid = normalized(c);
  final scored = [
    for (final v in vs)
      if (!inCrate.contains(v.trackId) && v.vector.length == dim)
        (v.trackId, cosine(centroid, v.vector)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  return scored.take(limit).toList();
}
