import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/print.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart' show ProxyState;
import 'package:rust_api/rust_api.dart' as rust_api;

/// vps2vpn: told the port before our proxy replaces whatever is set now.
Future<void> Function(int port)? vpsBeforeSystemProxy;

abstract interface class SystemProxy {
  Future<bool> start(int port, List<String> bypassDomain, String? pacScript);

  Future<bool> stop();
}

abstract interface class SystemProxyOwnership {
  Future<rust_api.OwnershipSnapshot?> readOwnership();

  Future<bool> refreshIfCurrent(BigInt generation);
}

class _NativeSystemProxy implements SystemProxy, SystemProxyOwnership {
  const _NativeSystemProxy();

  @override
  Future<bool> start(int port, List<String> bypassDomain, String? pacScript) {
    return rust_api.startSystemProxy(
      port: port,
      bypassDomain: bypassDomain,
      pacScript: pacScript,
    );
  }

  @override
  Future<bool> stop() => rust_api.stopSystemProxy();

  @override
  Future<rust_api.OwnershipSnapshot?> readOwnership() =>
      rust_api.readSystemProxyOwnership();

  @override
  Future<bool> refreshIfCurrent(BigInt generation) =>
      rust_api.refreshSystemProxy(expectedGeneration: generation);
}

final systemProxyQueue = system.isDesktop && !safeModeBuild
    ? SystemProxyQueue(const _NativeSystemProxy())
    : null;

/// Exit's stop goes through the same queue as every other change, so a start
/// still waiting behind a slow call cannot turn the proxy back on after it.
/// A stop also clears settings someone else made, so it only undoes a start
/// of this run.
class SystemProxyQueue {
  final SystemProxy _proxy;
  Future<void> _tail = Future.value();
  int _pending = 0;
  bool _closed = false;
  bool _applied = false;
  ProxyState? _desired;

  SystemProxyQueue(this._proxy);

  Future<void> apply(ProxyState state) {
    _desired = state;
    return _enqueue(() async {
      if (_closed || !identical(state, _desired)) {
        return;
      }
      if (state.isStart && state.systemProxy) {
        await _start(state);
      } else {
        await _stop();
      }
    });
  }

  Future<void> refresh({required bool Function() isCurrent}) {
    return _enqueue(() async {
      final state = _desired;
      if (_closed ||
          !isCurrent() ||
          state == null ||
          !state.isStart ||
          !state.systemProxy) {
        return;
      }
      await _start(state);
    });
  }

  Future<void> repairDrift({
    required ProxyState expectedState,
    required bool Function() isCurrent,
    Future<void> Function()? onMismatch,
  }) {
    return _enqueue(() async {
      final proxy = _proxy;
      bool allowed() =>
          !_closed &&
          identical(expectedState, _desired) &&
          expectedState.isStart &&
          expectedState.systemProxy &&
          isCurrent();
      if (proxy is! SystemProxyOwnership || !allowed()) return;
      final ownership = proxy as SystemProxyOwnership;
      final rust_api.OwnershipSnapshot? observed;
      try {
        observed = await ownership.readOwnership();
      } catch (error) {
        commonPrint.log(
          'Unable to verify system proxy ownership: ${error.runtimeType}',
          logLevel: LogLevel.warning,
        );
        return;
      }
      if (!allowed() || observed?.status != rust_api.OwnershipStatus.mismatch) {
        return;
      }
      await onMismatch?.call();
      if (!allowed()) return;
      try {
        await vpsBeforeSystemProxy?.call(expectedState.port);
      } catch (_) {}
      if (!allowed()) return;
      final ok = await ownership.refreshIfCurrent(observed!.generation);
      _applied = true;
      if (!ok) _logFailure();
    });
  }

  Future<void> close() {
    _closed = true;
    return _enqueue(_stop);
  }

  Future<void> _start(ProxyState state) async {
    try {
      await vpsBeforeSystemProxy?.call(state.port);
    } catch (_) {}
    try {
      final ok = await _proxy.start(
        state.port,
        state.bassDomain,
        state.pacScript,
      );
      // A false result can come after some settings were already written
      // (one network service of several, PAC but not bypass). Keep the
      // responsibility to clear them, or the system is left pointing at a
      // port nothing listens on once the app stops.
      _applied = true;
      if (!ok) {
        _logFailure();
      }
    } catch (_) {
      _applied = true;
      rethrow;
    }
  }

  Future<void> _stop() async {
    if (!_applied) {
      return;
    }
    if (!await _proxy.stop()) {
      _logFailure();
      return;
    }
    _applied = false;
  }

  void _logFailure() {
    commonPrint.log('update system proxy failed', logLevel: LogLevel.warning);
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final runNow = _pending == 0;
    _pending++;
    final next = runNow ? Future.sync(task) : _tail.then((_) => task());
    return _tail = next
        .catchError((Object error) {
          commonPrint.log(
            'update system proxy failed: $error',
            logLevel: LogLevel.warning,
          );
        })
        .whenComplete(() {
          _pending--;
        });
  }
}

String proxyEnvCommand(int port, {required bool isWindows}) {
  final url = 'http://127.0.0.1:$port';
  // PowerShell (the default Windows terminal) assigns with `$env:NAME="..."`;
  // `set $env:...` is neither valid PowerShell nor valid cmd.
  return isWindows ? '\$env:all_proxy="$url"' : 'export all_proxy=$url';
}
