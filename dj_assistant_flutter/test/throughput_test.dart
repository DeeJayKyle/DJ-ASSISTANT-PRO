import 'package:dj_assistant/services/cloud/throughput.dart';
import 'package:flutter_test/flutter_test.dart';

class _Busy implements Exception {}

void main() {
  test('the limiter widens on success and halves when busy', () async {
    final l = AdaptiveLimiter(
      start: 4,
      max: 10,
      // long enough that the second busy answer below is in the same spell,
      // however slow the machine
      cooldown: const Duration(minutes: 1),
    );
    for (var i = 0; i < 100; i++) {
      await l.run(() async => i);
    }
    expect(l.width, 10);
    l.backOff();
    expect(l.width, 5);
    // the same busy spell narrows once
    l.backOff();
    expect(l.width, 5);
    expect(l.throttled, 2);
  });

  test('never more requests at once than allowed', () async {
    final l = AdaptiveLimiter(start: 3, max: 3);
    var now = 0, most = 0;
    await Future.wait([
      for (var i = 0; i < 40; i++)
        l.run(() async {
          now++;
          most = now > most ? now : most;
          await Future<void>.delayed(const Duration(milliseconds: 2));
          now--;
        }),
    ]);
    expect(most, 3);
  });

  test(
    'a simulated Gemini quota: the crew finds it and beats 3 at once',
    () async {
      // the "key" allows 16 requests at once; more get HTTP 429
      const quota = 16, requests = 400, latency = Duration(milliseconds: 10);
      var now = 0;
      Future<int> call(int i) async {
        if (now >= quota) throw _Busy();
        now++;
        await Future<void>.delayed(latency);
        now--;
        return i;
      }

      final l = AdaptiveLimiter(
        start: 6,
        max: 24,
        cooldown: const Duration(milliseconds: 20),
      );
      final sw = Stopwatch()..start();
      var done = 0;
      await runPool(
        List.generate(requests, (i) => i),
        () => l.width * 2,
        () async => false,
        (i) async {
          for (;;) {
            try {
              await l.run(() => call(i), isThrottle: (e) => e is _Busy);
              done++;
              return;
            } on _Busy {
              // retried, as GeminiCloudService does
            }
          }
        },
      );
      sw.stop();
      expect(done, requests);
      // three at once would need requests / 3 × latency
      final threeAtOnce = latency * (requests ~/ 3);
      expect(sw.elapsed, lessThan(threeAtOnce * 0.6));
      expect(l.width, greaterThan(3));
    },
  );

  test('the pool stops between items when asked', () async {
    var started = 0;
    var stop = false;
    await runPool(List.generate(50, (i) => i), () => 2, () async => stop, (
      i,
    ) async {
      started++;
      if (started == 5) stop = true;
      await Future<void>.delayed(Duration.zero);
    });
    expect(started, lessThan(10));
  });

  test('prefetch keeps order, carries errors and runs ahead', () async {
    final gate = Gate(4);
    var made = 0;
    final out = <(int, int?, Object?)>[];
    await for (final x in prefetch<int, int>(
      List.generate(20, (i) => i),
      (i) => gate.run(() async {
        made++;
        if (i == 7) throw StateError('bad file');
        return i * 10;
      }),
      ahead: 8,
    )) {
      // by the first result, several more are already being made
      if (out.isEmpty) {
        await Future<void>.delayed(Duration.zero);
        expect(made, greaterThan(1));
      }
      out.add(x);
    }
    expect([for (final x in out) x.$1], List.generate(20, (i) => i));
    expect(out[3].$2, 30);
    expect(out[7].$3, isA<StateError>());
  });
}
