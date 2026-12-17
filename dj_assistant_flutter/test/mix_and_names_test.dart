import 'dart:convert';

import 'package:dj_assistant/core/name_duplicates.dart';
import 'package:dj_assistant/online/http_online.dart';
import 'package:dj_assistant/services/cloud/mix_tracklist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('mix tracklists', () {
    test('leading and trailing timestamps, numbering and brackets', () {
      final t = parseMixTracklist('''
Tracklist
1. 0:00 Artist One - First Song
02) [03:45] Artist Two – Second Song (Original Mix)
• (1:02:03) Artist Three — Third Song
Artist Four - Fourth Song 1:10:00
Artist Five - Fifth Song - [1:15:30]
0:99 Bad - Time
just some text 5:00
https://example.com/x
''');
      expect(
        [for (final l in t) '${l.atSec}|${l.artist}|${l.title}'],
        [
          '0|Artist One|First Song',
          '225|Artist Two|Second Song (Original Mix)',
          '3723|Artist Three|Third Song',
          '4200|Artist Four|Fourth Song',
          '4530|Artist Five|Fifth Song',
        ],
      );
    });

    test('unnamed tracks and links', () {
      const text =
          '0:00 ID - ID\n2:00 Unknown\n4:00 Real Artist - Song https://buy.example/x';
      expect(parseMixTracklist(text).single.title, 'Song');
      final all = parseMixTracklist(text, includeUnknown: true);
      expect(all.where((l) => l.unknown), hasLength(2));
    });

    test('a remix credit between song and performer is reordered', () {
      final l = parseMixTracklist('5:00 Song Name - Kofi Remix - Lagos Lights')
          .single;
      // CrateLoom: "Artist - Song Remix - Remixer" style lists
      expect(l.artist, 'Lagos Lights');
      expect(l.title, 'Song Name (Kofi Remix)');
    });

    test('a comment is used when the description has no list', () {
      final comment = [
        for (var i = 0; i < 6; i++) '${i * 3}:00 Artist $i - Song $i',
      ].join('\n');
      expect(
        bestMixTracklist('Thanks for listening', ['nice!', comment]),
        hasLength(6),
      );
      expect(bestMixTracklist('Thanks', ['0:00 A - B']), isEmpty);
    });

    test('HttpOnline reads the description and the top comments', () async {
      final asked = <String>[];
      final web = MockClient((r) async {
        asked.add(r.url.path.split('/').last);
        expect(r.url.queryParameters['key'], 'k');
        if (r.url.path.endsWith('/videos')) {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'snippet': {'title': 'Mix', 'description': '0:00 A - B'},
                },
              ],
            }),
            200,
          );
        }
        // comments off for this video
        return http.Response(
          jsonEncode({
            'error': {'message': 'commentsDisabled'},
          }),
          403,
        );
      });
      final v = await HttpOnline(client: web).youtubeVideo('k', 'abcdefghijk');
      expect(v.title, 'Mix');
      expect(v.description, '0:00 A - B');
      expect(v.comments, isEmpty);
      expect(asked, ['videos', 'commentThreads']);
    });
  });

  group('duplicates by name', () {
    test('co-artists in any order and feat. credits give one key', () {
      expect(
        nameKey('Lagos Lights & Kofi feat. Ama', 'Sunrise Groove'),
        nameKey('Kofi, Lagos Lights', 'Sunrise Groove (feat. Ama)'),
      );
      expect(
        nameKey('Lagos Lights', 'Sunrise Groove (Kofi Remix)').$3,
        isNot(nameKey('Lagos Lights', 'Sunrise Groove').$3),
      );
    });

    test('similarity and its early exit', () {
      expect(
        nameSimilarity(
          'lagos lights sunrise groove',
          'lagos lights sunrise grove',
        ),
        greaterThan(0.92),
      );
      expect(nameSimilarity('abc', 'xyz'), 0);
      expect(boundedDistance('kitten', 'sitting', 3), 3);
      expect(boundedDistance('kitten', 'sitting', 1), 2);
    });

    test('exact and near groups; versions and different songs kept apart', () {
      final g = findNameDuplicates([
        (1, 'Lagos Lights & Kofi', 'Sunrise Groove'),
        (2, 'Kofi, Lagos Lights', 'Sunrise Groove [feat. Ama]'),
        (3, 'Lagos Lights & Kofi', 'Sunrise Groove (Kofi Remix)'),
        (4, 'Deep Tenant', 'Warehouse Ninety Four'),
        (5, 'Deep Tenant', 'Warehouse Ninety Fuor'),
        (6, 'Deep Tenant', 'Basement Hours'),
        (7, '', 'No Artist'),
      ]);
      final sets = {for (final x in g) (x.ids.toSet().toString(), x.fuzzy)};
      expect(sets, {('{1, 2}', false), ('{4, 5}', true)});
    });
  });
}
