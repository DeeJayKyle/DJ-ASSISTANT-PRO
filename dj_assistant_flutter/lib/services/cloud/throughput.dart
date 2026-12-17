import 'dart:async';
import 'dart:collection';

/// How many requests run at once, adjusted while a run goes: one more after
/// every [width] successes in a row, half as many (and a short pause) when
/// the service says it is busy (HTTP 429). This finds the fastest speed a
/// Gemini key allows without the DJ choosing a number.
class AdaptiveLimiter {
  AdaptiveLimiter({
    int start = 6,
    this.min = 1,
    this.max = 32,
    this.cooldown = const Duration(seconds: 3),
  }) : _width = start.clamp(min, max);

  final int min, max;
  final Duration cooldown;
  int _width;
  int _running = 0;
  int _streak = 0;
  int _throttled = 0;
  DateTime _pauseUntil = DateTime.fromMillisecondsSinceEpoch(0);
  final _waiting = Queue<Completer<void>>();

  /// Requests allowed at once right now.
  int get width => _width;

  /// Times the service said it was busy this run.
  int get throttled => _throttled;

  /// The service said it is busy: run half as many and pause a moment.
  void backOff() {
    _throttled++;
    _streak = 0;
    // many requests in flight see the same busy spell: narrow once for it
    if (DateTime.now().isBefore(_pauseUntil)) return;
    _width = (_width ~/ 2).clamp(min, max);
    _pauseUntil = DateTime.now().add(cooldown);
  }

  void _succeeded() {
    if (++_streak >= _width) {
      _streak = 0;
      if (_width < max) {
        _width++;
        _wake(); // the wider limit lets one more waiting request start
      }
    }
  }

  void _wake() {
    if (_waiting.isNotEmpty) _waiting.removeFirst().complete();
  }

  Future<void> _acquire() async {
    while (true) {
      final wait = _pauseUntil.difference(DateTime.now());
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (_running < _width) {
        _running++;
        return;
      }
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
  }

  void _release() {
    _running--;
    _wake();
  }

  /// Runs [f] when a slot is free. [isThrottle] says whether an error means
  /// the service is busy; that halves the width and the error is rethrown
  /// (the caller's own retries decide what happens next).
  Future<T> run<T>(
    Future<T> Function() f, {
    bool Function(Object error)? isThrottle,
  }) async {
    await _acquire();
    try {
      final r = await f();
      _succeeded();
      return r;
    } on Object catch (e) {
      if (isThrottle?.call(e) ?? false) backOff();
      rethrow;
    } finally {
      _release();
    }
  }
}

/// Runs [work] on every item, at most [width()] at a time (read before each
/// start, so it may change while the pool runs), stopping between items when
/// [stop] says so (pause waits inside it).
Future<void> runPool<T>(
  Iterable<T> items,
  int Function() width,
  Future<bool> Function() stop,
  Future<void> Function(T) work,
) async {
  final it = items.iterator;
  var halted = false;
  final running = <Future<void>>{};
  while (!halted) {
    while (running.length >= width().clamp(1, 1 << 20)) {
      await Future.any(running);
    }
    if (await stop()) {
      halted = true;
      break;
    }
    if (!it.moveNext()) break;
    final item = it.current;
    late final Future<void> f;
    f = work(item).whenComplete(() => running.remove(f));
    running.add(f);
  }
  await Future.wait(running);
}

/// Produces results of [make] for [items] ahead of the consumer, at most
/// [ahead] started and not yet taken, in the items' order. Used to slice
/// audio snippets with ffmpeg (on every core, through a [Gate]) while the
/// network workers send the ones already made.
Stream<(T, R?, Object?)> prefetch<T, R>(
  List<T> items,
  Future<R> Function(T) make, {
  int ahead = 32,
}) async* {
  final pending = Queue<(T, Future<(R?, Object?)>)>();
  var next = 0;
  void fill() {
    while (next < items.length && pending.length < ahead) {
      final item = items[next++];
      pending.add((
        item,
        make(item).then<(R?, Object?)>(
          (r) => (r, null),
          onError: (Object e) => (null, e),
        ),
      ));
    }
  }

  fill();
  while (pending.isNotEmpty) {
    final (item, f) = pending.removeFirst();
    final (r, e) = await f;
    fill();
    yield (item, r, e);
  }
}

/// A plain counting gate: at most [width] holders at once.
class Gate {
  Gate(this.width);
  final int width;
  int _in = 0;
  final _q = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() f) async {
    if (_in >= width) {
      final c = Completer<void>();
      _q.add(c);
      await c.future;
    }
    _in++;
    try {
      return await f();
    } finally {
      _in--;
      if (_q.isNotEmpty) _q.removeFirst().complete();
    }
  }
}
