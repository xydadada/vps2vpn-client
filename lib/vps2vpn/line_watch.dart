import 'dart:async';
import 'dart:convert';

class VpsLineReport {
  VpsLineReport(this.key, this.ok);

  final String key;
  final bool ok;
  Duration? retryAt;
  int failures = 0;
}

class VpsLineHealth {
  VpsLineHealth({
    this.threshold = 3,
    this.renewAfter = const Duration(hours: 6),
  });

  final int threshold;
  final Duration renewAfter;
  final _fails = <String, int>{};
  final _down = <String>{};
  final _pending = <String, VpsLineReport>{};
  final _renewAt = <String, Duration>{};

  bool? record(String key, bool ok) {
    bool? change;
    if (ok) {
      _fails.remove(key);
      _renewAt.remove(key);
      if (_down.remove(key)) change = true;
    } else {
      final n = (_fails[key] ?? 0) + 1;
      _fails[key] = n < threshold ? n : threshold;
      if (n >= threshold && _down.add(key)) change = false;
    }
    if (change != null) _pending[key] = VpsLineReport(key, change);
    return change;
  }

  VpsLineReport? pending(String key, Duration now) {
    final renewAt = _renewAt[key];
    if (!_pending.containsKey(key) &&
        _down.contains(key) &&
        renewAt != null &&
        now >= renewAt) {
      _pending[key] = VpsLineReport(key, false);
    }
    final report = _pending[key];
    final retryAt = report?.retryAt;
    return retryAt == null || now >= retryAt ? report : null;
  }

  void complete(VpsLineReport report, bool delivered, Duration now) {
    if (!identical(_pending[report.key], report)) return;
    if (delivered) {
      _pending.remove(report.key);
      if (!report.ok) _renewAt[report.key] = now + renewAfter;
      return;
    }
    const minutes = [4, 8, 16, 30];
    report.retryAt = now + Duration(minutes: minutes[report.failures]);
    if (report.failures < minutes.length - 1) report.failures++;
  }

  void retain(Set<String> keys) {
    _fails.removeWhere((key, _) => !keys.contains(key));
    _down.removeWhere((key) => !keys.contains(key));
    _pending.removeWhere((key, _) => !keys.contains(key));
    _renewAt.removeWhere((key, _) => !keys.contains(key));
  }
}

class VpsWatchedLine {
  const VpsWatchedLine({
    required this.name,
    required this.kind,
    required this.host,
    required this.testUrl,
  });

  final String name;
  final String kind;
  final String host;
  final String testUrl;

  String get key => jsonEncode([kind, host]);
}

class VpsLineWatch {
  VpsLineWatch({
    required this.lines,
    required this.probe,
    required this.report,
    this.active,
    this.interval = const Duration(minutes: 4),
    this.elapsed,
  });

  final Future<List<VpsWatchedLine>?> Function() lines;

  /// [maxAge] is how old a check the core already made may be and still
  /// answer for this one; [Duration.zero] asks for a new dial.
  final Future<bool> Function(VpsWatchedLine line, Duration maxAge) probe;
  final Future<bool> Function(VpsWatchedLine, bool) report;

  /// False when nothing went through the lines since the last round: that
  /// round is skipped, because each probe is a dial on the user's own line
  /// and an idle client has nothing to tell the panel. Null means always.
  final Future<bool> Function()? active;
  final Duration interval;
  final Duration Function()? elapsed;
  final _clock = Stopwatch()..start();
  final _health = VpsLineHealth();
  Timer? _timer;
  Future<void>? _inFlight;
  bool _freshRequested = false;
  bool _closed = false;

  Duration _now() => elapsed?.call() ?? _clock.elapsed;

  void start() => _schedule();

  void _schedule() {
    _timer?.cancel();
    if (!_closed && _inFlight == null) {
      _timer = Timer(interval, () => unawaited(checkNow()));
    }
  }

  /// [fresh] dials every line instead of taking the core's recent checks, for
  /// a new network or a wake, where those checks describe the old path.
  Future<void> checkNow({bool fresh = false}) {
    if (_closed) return Future.value();
    if (fresh) _freshRequested = true;
    if (_inFlight case final running?) return running;
    _timer?.cancel();
    return _inFlight = Future<void>.microtask(_run);
  }

  Future<void> _run() async {
    try {
      if (_closed) return;
      if (active case final active? when !await active()) return;
      // Reading the traffic counter again would make the retry look idle.
      while (!_closed) {
        final fresh = _freshRequested;
        _freshRequested = false;
        await _check(fresh);
        if (!_freshRequested) break;
      }
    } catch (_) {
      return;
    } finally {
      _inFlight = null;
      _schedule();
    }
  }

  Future<void> _check(bool fresh) async {
    try {
      // A record younger than one round was made after the last round, so it
      // is never counted twice; the core's lazy groups refresh theirs every
      // two minutes while traffic flows, which leaves this watch nothing to dial.
      final maxAge = fresh ? Duration.zero : interval;
      final current = await lines();
      if (_closed || _freshRequested || current == null) return;
      _health.retain({for (final line in current) line.key});
      final endpoints = <String, List<VpsWatchedLine>>{};
      for (final line in current) {
        (endpoints[line.key] ??= []).add(line);
      }
      for (final alternatives in endpoints.values) {
        if (_closed || _freshRequested) return;
        var ok = false;
        var unknown = false;
        for (final line in alternatives) {
          try {
            ok = await probe(line, maxAge);
          } catch (_) {
            unknown = true;
          }
          if (_closed || _freshRequested) return;
          if (ok) break;
        }
        // An unanswered probe is neither a failure nor a reason to skip the
        // other servers. A working alternative is still positive evidence.
        if (!ok && unknown) continue;
        final line = alternatives.first;
        _health.record(line.key, ok);
        final pending = _health.pending(line.key, _now());
        if (pending == null) continue;
        var delivered = false;
        try {
          delivered = await report(line, pending.ok);
        } catch (_) {}
        if (_closed) return;
        _health.complete(pending, delivered, _now());
      }
    } catch (_) {
      // An unanswered Core request is not evidence that a node is down.
    }
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
  }
}
