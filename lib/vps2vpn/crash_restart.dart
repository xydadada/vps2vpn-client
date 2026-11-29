/// Lets a Core that died while connected come back on its own, a few times
/// in a window and never in a loop: a Core that keeps dying stays down.
class VpsCrashRestarts {
  VpsCrashRestarts({
    this.limit = 3,
    this.window = const Duration(minutes: 5),
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _clock();

  final int limit;
  final Duration window;
  final Duration Function() _elapsed;
  final _recent = <Duration>[];
  Duration _last = Duration.zero;

  static Duration Function() _clock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  /// Whether one more automatic restart fits; counts it when it does.
  bool take() {
    final reading = _elapsed();
    final now = reading < _last ? _last : reading;
    _last = now;
    _recent.removeWhere((at) => now - at >= window);
    if (_recent.length >= limit) return false;
    _recent.add(now);
    return true;
  }
}
