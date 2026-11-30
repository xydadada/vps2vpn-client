import 'dart:async';

import 'package:fl_clash/common/proxy.dart';
import 'package:fl_clash/models/models.dart' show ProxyState;
import 'package:flutter_test/flutter_test.dart';
import 'package:rust_api/rust_api.dart' as rust_api;

class _FakeProxy implements SystemProxy {
  final List<String> calls = [];
  Future<bool>? held;
  Error? failure;

  Future<bool> _call(String name) async {
    calls.add(name);
    final error = failure;
    failure = null;
    if (error != null) {
      throw error;
    }
    final result = held ?? Future.value(true);
    held = null;
    return result;
  }

  @override
  Future<bool> start(int port, List<String> bypassDomain, String? pacScript) {
    return _call('start $port');
  }

  @override
  Future<bool> stop() => _call('stop');
}

class _OwnedProxy extends _FakeProxy implements SystemProxyOwnership {
  Future<rust_api.OwnershipSnapshot?>? observation;
  BigInt generation = BigInt.one;
  int repaired = 0;

  @override
  Future<rust_api.OwnershipSnapshot?> readOwnership() {
    calls.add('observe');
    return observation ??
        Future.value(_ownership(rust_api.OwnershipStatus.mismatch));
  }

  @override
  Future<bool> refreshIfCurrent(BigInt expectedGeneration) async {
    calls.add('refresh $expectedGeneration');
    if (expectedGeneration != generation) return false;
    repaired++;
    generation += BigInt.one;
    return true;
  }
}

rust_api.OwnershipSnapshot _ownership(rust_api.OwnershipStatus status) {
  return rust_api.OwnershipSnapshot(
    generation: BigInt.one,
    status: status,
    ownedCount: 0,
    mismatchCount: 0,
    unknownCount: 0,
    partialCount: 0,
  );
}

ProxyState _state({required bool isStart}) {
  return ProxyState(
    isStart: isStart,
    systemProxy: true,
    bassDomain: const [],
    port: 7890,
  );
}

void main() {
  test(
    'repair uses only a confirmed native mismatch and sampled generation',
    () async {
      final proxy = _OwnedProxy();
      final queue = SystemProxyQueue(proxy);
      final state = _state(isStart: true);
      await queue.apply(state);

      await queue.repairDrift(expectedState: state, isCurrent: () => true);

      expect(proxy.calls, ['start 7890', 'observe', 'refresh 1']);
      expect(proxy.repaired, 1);
    },
  );

  test(
    'unknown partial inactive owned and unsupported observations do not write',
    () async {
      for (final status in [
        rust_api.OwnershipStatus.unknown,
        rust_api.OwnershipStatus.partiallyApplied,
        rust_api.OwnershipStatus.inactive,
        rust_api.OwnershipStatus.owned,
        null,
      ]) {
        final proxy = _OwnedProxy()
          ..observation = Future.value(
            status == null ? null : _ownership(status),
          );
        final queue = SystemProxyQueue(proxy);
        final state = _state(isStart: true);
        await queue.apply(state);

        await queue.repairDrift(expectedState: state, isCurrent: () => true);

        expect(proxy.calls, ['start 7890', 'observe']);
        expect(proxy.repaired, 0);
      }
    },
  );

  test(
    'a newer desired configuration invalidates a delayed observation',
    () async {
      final probe = Completer<rust_api.OwnershipSnapshot?>();
      final proxy = _OwnedProxy()..observation = probe.future;
      final queue = SystemProxyQueue(proxy);
      final state = _state(isStart: true);
      await queue.apply(state);
      final repair = queue.repairDrift(
        expectedState: state,
        isCurrent: () => true,
      );
      await pumpEventQueue();
      final stop = queue.apply(_state(isStart: false));
      probe.complete(_ownership(rust_api.OwnershipStatus.mismatch));
      await Future.wait([repair, stop]);

      expect(proxy.calls, ['start 7890', 'observe', 'stop']);
      expect(proxy.repaired, 0);
    },
  );

  test(
    'revoked takeover authorization prevents a sampled mismatch from writing',
    () async {
      final proxy = _OwnedProxy();
      final queue = SystemProxyQueue(proxy);
      final state = _state(isStart: true);
      await queue.apply(state);
      var allowed = true;
      var beforeRefresh = 0;
      addTearDown(() => vpsBeforeSystemProxy = null);
      vpsBeforeSystemProxy = (_) async => beforeRefresh++;

      await queue.repairDrift(
        expectedState: state,
        isCurrent: () => allowed,
        onMismatch: () async => allowed = false,
      );

      expect(proxy.calls, ['start 7890', 'observe']);
      expect(proxy.repaired, 0);
      expect(beforeRefresh, 0);
    },
  );

  test(
    'native generation refusal cannot be replaced with an unconditional start',
    () async {
      final proxy = _OwnedProxy();
      final queue = SystemProxyQueue(proxy);
      final state = _state(isStart: true);
      await queue.apply(state);

      await queue.repairDrift(
        expectedState: state,
        isCurrent: () => true,
        onMismatch: () async => proxy.generation = BigInt.two,
      );

      expect(proxy.calls, ['start 7890', 'observe', 'refresh 1']);
      expect(proxy.repaired, 0);
    },
  );

  test('the port to be replaced is noted before our proxy goes on', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    addTearDown(() => vpsBeforeSystemProxy = null);
    vpsBeforeSystemProxy = (port) async {
      proxy.calls.add('note $port');
      throw StateError('a failing note does not stop the proxy');
    };

    await queue.apply(_state(isStart: true));

    expect(proxy.calls, ['note 7890', 'start 7890']);
  });

  test('applies changes in the order they come', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);

    unawaited(queue.apply(_state(isStart: true)));
    await queue.apply(_state(isStart: false));

    expect(proxy.calls, ['start 7890', 'stop']);
  });

  test('close stops last and drops the starts queued before it', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    final inFlight = Completer<bool>();
    proxy.held = inFlight.future;

    unawaited(queue.apply(_state(isStart: true)));
    await pumpEventQueue();
    unawaited(queue.apply(_state(isStart: true)));
    final closed = queue.close();
    await pumpEventQueue();
    expect(proxy.calls, ['start 7890']);

    inFlight.complete(true);
    await closed;
    await queue.apply(_state(isStart: true));

    expect(proxy.calls, ['start 7890', 'stop']);
  });

  test('a failing call does not stall the queue', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    proxy.failure = StateError('channel gone');

    await queue.apply(_state(isStart: true));
    await queue.apply(_state(isStart: false));

    expect(proxy.calls, ['start 7890', 'stop']);
  });

  test('leaves a proxy it never set alone', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);

    await queue.apply(_state(isStart: false));
    await queue.close();

    expect(proxy.calls, isEmpty);
  });

  test('clears a start that reported failure, which may have written '
      'part of the settings', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    proxy.held = Future.value(false);

    await queue.apply(_state(isStart: true));
    await queue.close();

    expect(proxy.calls, ['start 7890', 'stop']);
  });

  test('copies a terminal proxy command each shell accepts', () {
    expect(
      proxyEnvCommand(7890, isWindows: true),
      r'$env:all_proxy="http://127.0.0.1:7890"',
    );
    expect(
      proxyEnvCommand(7890, isWindows: false),
      'export all_proxy=http://127.0.0.1:7890',
    );
  });

  test('tries a failed stop again on close', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);

    await queue.apply(_state(isStart: true));
    proxy.held = Future.value(false);
    await queue.apply(_state(isStart: false));
    await queue.close();
    await queue.close();

    expect(proxy.calls, ['start 7890', 'stop', 'stop']);
  });

  test('a delayed refresh cannot revive a newer stop', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    final inFlight = Completer<bool>();
    proxy.held = inFlight.future;
    unawaited(queue.apply(_state(isStart: true)));
    await pumpEventQueue();
    final refresh = queue.refresh(isCurrent: () => true);
    final stopped = queue.apply(_state(isStart: false));
    inFlight.complete(true);
    await Future.wait([refresh, stopped]);
    expect(proxy.calls, ['start 7890', 'stop']);
  });

  test('refresh checks authorization when its turn arrives', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    final inFlight = Completer<bool>();
    proxy.held = inFlight.future;
    unawaited(queue.apply(_state(isStart: true)));
    await pumpEventQueue();
    var allowed = true;
    final refresh = queue.refresh(isCurrent: () => allowed);
    allowed = false;
    inFlight.complete(true);
    await refresh;
    expect(proxy.calls, ['start 7890']);
  });

  test('refresh cannot start a closed or never configured queue', () async {
    final proxy = _FakeProxy();
    final queue = SystemProxyQueue(proxy);
    await queue.refresh(isCurrent: () => true);
    await queue.apply(_state(isStart: true));
    await queue.close();
    await queue.refresh(isCurrent: () => true);
    expect(proxy.calls, ['start 7890', 'stop']);
  });
}
