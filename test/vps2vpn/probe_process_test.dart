import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/vps2vpn/probe_process.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeProcess implements Process {
  final out = StreamController<List<int>>();
  final err = StreamController<List<int>>();
  final exited = Completer<int>();
  int kills = 0;
  bool exitWhenKilled = true;

  @override
  Stream<List<int>> get stdout => out.stream;
  @override
  Stream<List<int>> get stderr => err.stream;
  @override
  Future<int> get exitCode => exited.future;
  @override
  int get pid => 1;
  @override
  IOSink get stdin => throw UnsupportedError('not used by probes');

  void finish(int code, {bool closeStreams = true}) {
    if (!exited.isCompleted) exited.complete(code);
    if (closeStreams) {
      unawaited(out.close());
      unawaited(err.close());
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    if (exitWhenKilled) finish(-1);
    return exitWhenKilled;
  }
}

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'successful exit returns complete UTF-8 and releases its slot',
    () async {
      final children = <FakeProcess>[];
      final probe = VpsProcessProbe(
        start: (_, _) async {
          final child = FakeProcess();
          children.add(child);
          return child;
        },
      );
      for (var i = 0; i < 2; i++) {
        final result = probe.run('synthetic', const []);
        await settle();
        children.last.out.add(utf8.encode('网卡|InternetAccess\n'));
        children.last.finish(0);
        expect(await result, '网卡|InternetAccess\n');
        expect(children.last.kills, 0);
      }
      expect(children, hasLength(2));
    },
  );

  test('nonzero exit cannot return a partial online observation', () async {
    final child = FakeProcess();
    final probe = VpsProcessProbe(start: (_, _) async => child);
    final check = expectLater(
      probe.run('synthetic', const []),
      throwsA(VpsProbeFailure.exit),
    );
    child.out.add(utf8.encode('WLAN|InternetAccess\n'));
    child.finish(7);
    await check;
    expect(child.kills, 0);
  });

  test('stderr, malformed UTF-8 and oversized output are unknown', () async {
    for (final fault in ['stderr', 'utf8', 'large']) {
      final child = FakeProcess();
      final probe = VpsProcessProbe(
        start: (_, _) async => child,
        maxOutputBytes: 16,
      );
      final check = expectLater(
        probe.run('synthetic', const []),
        throwsA(isA<VpsProbeFailure>()),
      );
      if (fault == 'stderr') child.err.add(utf8.encode('failed'));
      if (fault == 'utf8') child.out.add([0xff]);
      if (fault == 'large') child.out.add(List.filled(17, 65));
      child.finish(0);
      await check;
    }
  });

  test('cancellation kills only the owned handle and is idempotent', () async {
    final child = FakeProcess();
    final cancellation = VpsProbeCancellation();
    final probe = VpsProcessProbe(start: (_, _) async => child);
    final check = expectLater(
      probe.run('synthetic', const [], cancellation: cancellation),
      throwsA(VpsProbeFailure.cancelled),
    );
    await settle();
    cancellation.cancel();
    cancellation.cancel();
    await check;
    await child.exitCode;
    expect(child.kills, 1);
  });

  test(
    'cancellation before a late start still reaps the owned child',
    () async {
      final starting = Completer<Process>();
      final child = FakeProcess();
      final cancellation = VpsProbeCancellation();
      var starts = 0;
      final probe = VpsProcessProbe(
        start: (_, _) {
          starts++;
          return starting.future;
        },
      );
      final check = expectLater(
        probe.run('synthetic', const [], cancellation: cancellation),
        throwsA(VpsProbeFailure.cancelled),
      );
      cancellation.cancel();
      await check;
      await expectLater(
        probe.run('synthetic', const []),
        throwsA(VpsProbeFailure.busy),
      );
      expect(starts, 1);
      starting.complete(child);
      await child.exitCode;
      await settle();
      expect(child.kills, 1);
    },
  );

  test('timeout retains the slot until termination is confirmed', () async {
    final child = FakeProcess()..exitWhenKilled = false;
    var starts = 0;
    final probe = VpsProcessProbe(
      start: (_, _) async {
        starts++;
        return child;
      },
      timeout: const Duration(milliseconds: 10),
    );
    await expectLater(
      probe.run('synthetic', const []),
      throwsA(VpsProbeFailure.timeout),
    );
    for (var i = 0; i < 10; i++) {
      await expectLater(
        probe.run('synthetic', const []),
        throwsA(VpsProbeFailure.busy),
      );
    }
    expect(starts, 1);
    expect(child.kills, 1);
    child.finish(-1);
    await settle();
  });

  test('a child stuck past the limit gives up its slot, a bounded number of '
      'times (#312)', () async {
    final stuck = Completer<Process>();
    final children = <FakeProcess>[];
    var starts = 0;
    final probe = VpsProcessProbe(
      start: (_, _) {
        starts++;
        if (starts == 1) return stuck.future;
        final child = FakeProcess()..exitWhenKilled = false;
        children.add(child);
        return Future.value(child);
      },
      timeout: const Duration(milliseconds: 10),
      abandonAfter: Duration.zero,
      maxAbandoned: 2,
    );
    await expectLater(
      probe.run('synthetic', const []),
      throwsA(VpsProbeFailure.timeout),
    );
    for (var i = 0; i < 2; i++) {
      await expectLater(
        probe.run('synthetic', const []),
        throwsA(VpsProbeFailure.timeout),
      );
    }
    expect(starts, 3);
    await expectLater(
      probe.run('synthetic', const []),
      throwsA(VpsProbeFailure.busy),
      reason: 'two children already left waiting: no more',
    );
    expect(starts, 3);

    final late = FakeProcess();
    stuck.complete(late);
    await settle();
    await settle();
    expect(late.kills, 1, reason: 'a late start is killed at once');
    await expectLater(
      probe.run('synthetic', const []),
      throwsA(VpsProbeFailure.timeout),
    );
    expect(starts, 4);
    for (final child in children) {
      child.finish(-1);
    }
    await settle();
  });

  test(
    'start error releases the slot and pre-cancelled requests never start',
    () async {
      var starts = 0;
      final probe = VpsProcessProbe(
        start: (_, _) async {
          starts++;
          throw const ProcessException('synthetic', []);
        },
      );
      for (var i = 0; i < 2; i++) {
        await expectLater(
          probe.run('synthetic', const []),
          throwsA(VpsProbeFailure.start),
        );
      }
      final cancel = VpsProbeCancellation()..cancel();
      await expectLater(
        probe.run('synthetic', const [], cancellation: cancel),
        throwsA(VpsProbeFailure.cancelled),
      );
      expect(starts, 2);
    },
  );

  test('exit without pipe EOF has a separate bounded drain budget', () async {
    final child = FakeProcess();
    final probe = VpsProcessProbe(
      start: (_, _) async => child,
      drainTimeout: const Duration(milliseconds: 10),
    );
    final check = expectLater(
      probe.run('synthetic', const []),
      throwsA(VpsProbeFailure.output),
    );
    child.finish(0, closeStreams: false);
    await check;
    expect(child.kills, 0);
    await child.out.close();
    await child.err.close();
  });

  test(
    'real owned Linux child exits after timeout and the runner recovers',
    () async {
      Process? child;
      final probe = VpsProcessProbe(
        start: (file, args) async => child = await Process.start(file, args),
        timeout: const Duration(milliseconds: 150),
      );
      for (var i = 0; i < 3; i++) {
        child = null;
        await expectLater(
          probe.run('python3', const ['-c', 'import time; time.sleep(30)']),
          throwsA(VpsProbeFailure.timeout),
        );
        expect(child, isNotNull);
        expect(
          await child!.exitCode.timeout(const Duration(seconds: 2)),
          isNot(0),
        );
        await settle();
      }
    },
    skip: !Platform.isLinux,
  );
}
