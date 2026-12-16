import 'package:dj_assistant/core/beatgrid.dart';
import 'package:flutter_test/flutter_test.dart';

/// Half or double time can't be heard; the genre settles it.
void main() {
  test('genre ranges match whole words', () {
    expect(genreTempoRange('Drum & Bass'), (160.0, 185.0));
    expect(genreTempoRange('Liquid Funk / DnB'), (160.0, 185.0));
    expect(genreTempoRange('Afro House'), (110.0, 135.0));
    expect(genreTempoRange('Hip-Hop'), (65.0, 115.0));
    expect(genreTempoRange('Lighthouse Pop'), isNull);
    expect(genreTempoRange(null), isNull);
    expect(foldBpmForGenre(87, 'Drum & Bass'), 174);
    expect(foldBpmForGenre(174, 'Drum & Bass'), isNull, reason: 'already in');
    expect(foldBpmForGenre(145, 'R&B'), 72.5);
    expect(foldBpmForGenre(64, 'Techno'), 128);
    expect(foldBpmForGenre(100, 'Pop'), isNull, reason: 'no reliable range');
  });
}
