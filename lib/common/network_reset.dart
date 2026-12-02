import 'dart:async';
import 'dart:math';

/// What became of one request for a full network reset.
enum NetworkResetOutcome {
  /// The Core reset, or had already carried out this request.
  applied,

  /// Nothing is left to reset: the proxy was stopped, or the Core the
  /// request was meant for has been replaced by one that started after it.
  skipped,

  /// The reset may not have happened: the Core could not be reached or did
  /// not answer. The request is safe to send again, since the Core carries
  /// out each one at most once.
  retry,
}

/// The Core's answer to a reset request: which Core it is, and whether this
/// call closed the connections.
class NetworkResetState {
  const NetworkResetState({this.instance = '', this.applied = false});

  /// A Core too old to answer reset its connections unconditionally.
  factory NetworkResetState.fromJson(Object? data) {
    if (data is! Map) {
      return const NetworkResetState(applied: true);
    }
    final instance = data['instance'];
    return NetworkResetState(
      instance: instance is String ? instance : '',
      applied: data['applied'] == true,
    );
  }

  final String instance;
  final bool applied;
}

/// One path change that asks for a full reset. [generation] grows with
/// every change of one [host], which names the trigger; [session] is the
/// Core that was running when the change was seen.
class NetworkResetRequest {
  const NetworkResetRequest({
    required this.host,
    required this.generation,
    this.session,
  });

  final String host;
  final int generation;
  final Object? session;

  @override
  String toString() => 'NetworkResetRequest($host, $generation, $session)';
}

String _newHostToken() {
  final random = Random.secure();
  return List.generate(
    8,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// Decides when the desktop Core needs a full network reset: after a wake
/// from sleep, and when the default route moves to another interface, but
/// not for the address and route churn of a network it stays on. Connections
/// and QUIC sessions opened over the old path otherwise hang until they time
/// out.
///
/// A wake and the reconnect that follows it arrive as a burst of reports, so
/// the reset waits for [quiet] without a new report, and at most [maxDelay]
/// after the first one that asked for it. Those bound when a reset is asked
/// for, not when it is done.
///
/// One reset runs at a time. A change seen while one runs waits for it, and
/// only the latest change is then sent, so an answer to an older request
/// never settles a newer one. A reset that may not have happened is sent
/// again after each of [retryDelays], then given up until the next change
/// (#227).
class NetworkResetTrigger {
  NetworkResetTrigger({
    required this.onReset,
    this.session,
    this.quiet = const Duration(seconds: 2),
    this.maxDelay = const Duration(seconds: 8),
    this.retryDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
    this.log,
  });

  final FutureOr<NetworkResetOutcome> Function(NetworkResetRequest request)
  onReset;

  /// Names the running Core, read when a change is seen.
  final Object? Function()? session;
  final Duration quiet;
  final Duration maxDelay;
  final List<Duration> retryDelays;
  final void Function(String message)? log;

  final String _host = _newHostToken();

  String? _defaultInterface;
  Timer? _quietTimer;
  Timer? _maxTimer;
  Timer? _retryTimer;

  /// The latest change that asks for a reset, and the latest one that no
  /// longer needs one.
  int _wanted = 0;
  int _settled = 0;
  Object? _session;
  bool _running = false;
  bool _disposed = false;
  int _retryGeneration = 0;
  int _retries = 0;

  /// A burst of reports is still settling.
  bool get isPending => _quietTimer != null;

  /// A reset is being sent, waits to be sent again, or waits for its burst.
  bool get hasDebt => _wanted > _settled;

  bool get isRunning => _running;

  /// Takes one network report and answers whether it asks for a reset. The
  /// first report only sets what the default interface is; one without a
  /// default interface leaves nothing to reset onto, so the reset waits for
  /// the network that comes back.
  bool report({required bool resumed, required String defaultInterface}) {
    if (_disposed) {
      return false;
    }
    final previous = _defaultInterface;
    _defaultInterface = defaultInterface;
    final moved =
        previous != null &&
        defaultInterface.isNotEmpty &&
        defaultInterface != previous;
    final asks = resumed || moved;
    if (asks) {
      _wanted++;
      _session = session?.call();
    }
    // Any report while one is pending belongs to the same burst.
    if (asks || isPending) {
      _quietTimer?.cancel();
      _quietTimer = Timer(quiet, _fire);
      _maxTimer ??= Timer(maxDelay, _fire);
    }
    return asks;
  }

  void _fire() {
    _cancelBurst();
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_disposed || _running || !hasDebt || isPending) {
      return;
    }
    _retryTimer?.cancel();
    _retryTimer = null;
    final request = NetworkResetRequest(
      host: _host,
      generation: _wanted,
      session: _session,
    );
    if (request.generation != _retryGeneration) {
      _retryGeneration = request.generation;
      _retries = 0;
    }
    _running = true;
    final started = DateTime.now();
    NetworkResetOutcome outcome;
    try {
      outcome = await onReset(request);
    } catch (error) {
      log?.call('network reset ${request.generation} failed: $error');
      outcome = NetworkResetOutcome.retry;
    } finally {
      _running = false;
    }
    if (_disposed) {
      return;
    }
    final elapsed = DateTime.now().difference(started).inMilliseconds;
    log?.call(
      'network reset ${request.generation}: ${outcome.name} in ${elapsed}ms'
      '${_retries > 0 ? ' (retry $_retries)' : ''}',
    );
    switch (outcome) {
      case NetworkResetOutcome.applied:
      case NetworkResetOutcome.skipped:
        _settle(request.generation);
      case NetworkResetOutcome.retry:
        if (request.generation < _wanted) {
          // A newer change is waiting; it is the one to send.
          break;
        }
        if (_retries < retryDelays.length) {
          _retryTimer = Timer(retryDelays[_retries++], () {
            _retryTimer = null;
            unawaited(_drain());
          });
          return;
        }
        log?.call(
          'network reset ${request.generation} given up after $_retries'
          ' retries',
        );
        _settle(request.generation);
    }
    // A burst that ended while this reset ran found it busy.
    unawaited(_drain());
  }

  void _settle(int generation) {
    if (generation > _settled) {
      _settled = generation;
    }
  }

  void _cancelBurst() {
    _quietTimer?.cancel();
    _quietTimer = null;
    _maxTimer?.cancel();
    _maxTimer = null;
  }

  /// Drops any reset not sent yet, for a stop or exit; one already sent
  /// finishes, and its answer is ignored.
  void dispose() {
    _disposed = true;
    _cancelBurst();
    _retryTimer?.cancel();
    _retryTimer = null;
  }
}
