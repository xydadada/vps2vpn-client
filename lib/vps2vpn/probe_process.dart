import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef VpsProbeStart = Future<Process> Function(String, List<String>);

class VpsProbeCancellation {
  bool _cancelled = false;
  final _listeners = <void Function()>{};

  bool get cancelled => _cancelled;

  void cancel() {
    if (cancelled) return;
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  void Function() listen(void Function() listener) {
    if (cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
    return () => _listeners.remove(listener);
  }
}

enum VpsProbeFailure implements Exception {
  busy,
  cancelled,
  timeout,
  start,
  exit,
  output,
}

/// A timed-out caller cannot release a child which has not actually exited.
/// One that stays unconfirmed for [abandonAfter] gives its slot up, so one
/// stuck start or exit does not end the probe for the app's whole life
/// (#312); at most [maxAbandoned] such children are ever left waiting.
class VpsProcessProbe {
  VpsProcessProbe({
    VpsProbeStart? start,
    this.timeout = const Duration(seconds: 5),
    this.drainTimeout = const Duration(milliseconds: 500),
    this.maxOutputBytes = 64 * 1024,
    this.abandonAfter = const Duration(minutes: 1),
    this.maxAbandoned = 2,
  }) : _start = start ?? ((file, args) => Process.start(file, args));

  final VpsProbeStart _start;
  final Duration timeout;
  final Duration drainTimeout;
  final int maxOutputBytes;
  final Duration abandonAfter;
  final int maxAbandoned;
  _ProbeFlight? _active;
  int _abandoned = 0;

  bool _release() {
    final active = _active;
    if (active == null) return true;
    final since = active.failedAt;
    if (since == null ||
        _abandoned >= maxAbandoned ||
        DateTime.now().difference(since) < abandonAfter) {
      return false;
    }
    active.abandoned = true;
    _abandoned++;
    _active = null;
    return true;
  }

  Future<String> run(
    String executable,
    List<String> arguments, {
    VpsProbeCancellation? cancellation,
  }) {
    if (cancellation?.cancelled == true) {
      return Future.error(VpsProbeFailure.cancelled);
    }
    if (!_release()) return Future.error(VpsProbeFailure.busy);
    final flight = _ProbeFlight(this);
    _active = flight;
    flight.begin(executable, arguments, cancellation);
    return flight.result.future;
  }
}

class _ProbeFlight {
  _ProbeFlight(this.owner);

  final VpsProcessProbe owner;
  final result = Completer<String>();
  final output = BytesBuilder(copy: false);
  final _streams = <StreamSubscription<List<int>>>[];
  Timer? _timer;
  void Function()? _unlisten;
  Process? _process;
  bool _exited = false;
  bool _killed = false;
  int _bytes = 0;
  bool _stderr = false;
  DateTime? failedAt;
  bool abandoned = false;

  void begin(
    String executable,
    List<String> arguments,
    VpsProbeCancellation? cancellation,
  ) {
    _timer = Timer(owner.timeout, () => _fail(VpsProbeFailure.timeout));
    _unlisten = cancellation?.listen(() => _fail(VpsProbeFailure.cancelled));
    unawaited(_run(executable, arguments));
  }

  void _finish() {
    _timer?.cancel();
    _unlisten?.call();
  }

  void _kill() {
    if (_process == null || _exited || _killed) return;
    _killed = true;
    try {
      _process!.kill(ProcessSignal.sigkill);
    } catch (_) {}
  }

  void _fail(VpsProbeFailure failure) {
    if (!result.isCompleted) {
      failedAt = DateTime.now();
      _finish();
      result.completeError(failure);
    }
    _kill();
  }

  Future<void> _read(Stream<List<int>> source, {required bool stderr}) {
    final done = Completer<void>();
    final stream = source.listen(
      (data) {
        _bytes += data.length;
        if (_bytes > owner.maxOutputBytes) _fail(VpsProbeFailure.output);
        if (stderr && data.isNotEmpty) _stderr = true;
        if (!stderr && !result.isCompleted) output.add(data);
      },
      onError: (Object _) {
        _fail(VpsProbeFailure.output);
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    _streams.add(stream);
    return done.future;
  }

  Future<void> _run(String executable, List<String> arguments) async {
    try {
      try {
        _process = await owner._start(executable, arguments);
      } catch (_) {
        _exited = true;
        _fail(VpsProbeFailure.start);
        return;
      }
      final drained = Future.wait([
        _read(_process!.stdout, stderr: false),
        _read(_process!.stderr, stderr: true),
      ]);
      if (result.isCompleted) _kill();
      final int code;
      try {
        code = await _process!.exitCode;
        _exited = true;
      } catch (_) {
        _fail(VpsProbeFailure.exit);
        return;
      }
      try {
        await drained.timeout(owner.drainTimeout);
      } catch (_) {
        _fail(VpsProbeFailure.output);
      }
      if (result.isCompleted) return;
      if (code != 0 || _stderr) {
        _fail(VpsProbeFailure.exit);
        return;
      }
      try {
        final text = utf8.decode(output.takeBytes());
        _finish();
        result.complete(text);
      } catch (_) {
        _fail(VpsProbeFailure.output);
      }
    } finally {
      for (final stream in _streams) {
        unawaited(stream.cancel().catchError((Object _) {}));
      }
      // A failed wait or a still-pending start keeps its slot. Do not spawn an
      // unbounded replacement pool when Windows cannot confirm termination.
      if (_exited && identical(owner._active, this)) owner._active = null;
      if (abandoned && _exited) {
        abandoned = false;
        owner._abandoned--;
      }
    }
  }
}
