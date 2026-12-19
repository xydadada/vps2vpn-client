import 'dart:async';

import 'package:fl_clash/vps2vpn/line_watch.dart';
import 'package:flutter_test/flutter_test.dart';

const line = VpsWatchedLine(
  name: 'A',
  kind: 'tuic',
  host: 'a.invalid',
  testUrl: 'https://probe.invalid',
);

void main() {
  test(
    'fresh failures renew a report before its 24-hour server expiry',
    () async {
      var elapsed = Duration.zero;
      var unknown = false;
      var healthy = false;
      final reports = <(Duration, bool)>[];
      final watch = VpsLineWatch(
        elapsed: () => elapsed,
        lines: () async => [line],
        probe: (_, _) async {
          if (unknown) throw StateError('No current observation');
          return healthy;
        },
        report: (_, ok) async {
          reports.add((elapsed, ok));
          return true;
        },
      );
      addTearDown(watch.dispose);
      await watch.checkNow();
      await watch.checkNow();
      expect(reports, isEmpty);
      await watch.checkNow();
      expect(reports, [(Duration.zero, false)]);
      elapsed = const Duration(hours: 5, minutes: 59);
      await watch.checkNow();
      expect(reports, hasLength(1));
      for (var hours = 6; hours <= 48; hours += 6) {
        elapsed = Duration(hours: hours);
        await watch.checkNow();
        expect(reports.last, (elapsed, false));
        expect(reports, hasLength(hours ~/ 6 + 1));
      }
      unknown = true;
      elapsed = const Duration(hours: 60);
      await watch.checkNow();
      expect(reports, hasLength(9));
      unknown = false;
      healthy = true;
      await watch.checkNow();
      expect(reports.last, (elapsed, true));
      elapsed = const Duration(hours: 72);
      await watch.checkNow();
      expect(reports, hasLength(10));
    },
  );

  test('renewal uses existing backoff and forgets removed endpoints', () {
    final health = VpsLineHealth(threshold: 1);
    health.record(line.key, false);
    final first = health.pending(line.key, Duration.zero)!;
    health.complete(first, true, Duration.zero);
    const due = Duration(hours: 6);
    final renewed = health.pending(line.key, due)!;
    health.complete(renewed, false, due);
    expect(health.pending(line.key, due + const Duration(minutes: 3)), isNull);
    expect(
      health.pending(line.key, due + const Duration(minutes: 4)),
      same(renewed),
    );
    health.retain({});
    health.complete(renewed, true, due + const Duration(minutes: 4));
    expect(health.pending(line.key, const Duration(days: 2)), isNull);
    health.record(line.key, false);
    expect(health.pending(line.key, const Duration(days: 2)), isNotNull);
  });

  test('delivery failure and recovery stay pending until acknowledged', () {
    final health = VpsLineHealth();
    const now = Duration.zero;
    for (var i = 0; i < 3; i++) {
      health.record(line.key, false);
    }
    final down = health.pending(line.key, now)!;
    health.complete(down, false, now);
    expect(health.pending(line.key, now + const Duration(minutes: 3)), isNull);
    expect(
      health.pending(line.key, now + const Duration(minutes: 4)),
      same(down),
    );
    health.record(line.key, true);
    final up = health.pending(line.key, now)!;
    health.complete(down, true, now);
    expect(health.pending(line.key, now), same(up));
    health.complete(up, false, now);
    expect(
      health.pending(line.key, now + const Duration(minutes: 4)),
      same(up),
    );
    health.complete(up, true, now);
    expect(health.pending(line.key, now), isNull);
  });

  test(
    'overlapping scans coalesce and disposal rejects a late probe',
    () async {
      final started = Completer<void>();
      final answer = Completer<bool>();
      var probes = 0;
      var reports = 0;
      final watch = VpsLineWatch(
        lines: () async => [line],
        probe: (_, _) async {
          if (++probes < 3) return false;
          started.complete();
          return answer.future;
        },
        report: (_, _) async {
          reports++;
          return true;
        },
      );
      addTearDown(watch.dispose);
      await watch.checkNow();
      await watch.checkNow();
      final run = watch.checkNow();
      await started.future;
      expect(watch.checkNow(), same(run));
      watch.dispose();
      answer.complete(false);
      await run;
      expect(reports, 0);
      await watch.checkNow();
      expect(probes, 3);
    },
  );

  test(
    'a reset supersedes a late failure and coalesces fresh checks',
    () async {
      final started = Completer<void>();
      final previous = Completer<bool>();
      final reports = <bool>[];
      final ages = <Duration>[];
      var activeChecks = 0;
      final watch = VpsLineWatch(
        active: () async => ++activeChecks <= 3,
        lines: () async => [line],
        probe: (_, age) async {
          ages.add(age);
          if (ages.length < 3) return false;
          if (ages.length == 3) {
            started.complete();
            return previous.future;
          }
          return true;
        },
        report: (_, ok) async {
          reports.add(ok);
          return true;
        },
      );
      addTearDown(watch.dispose);
      await watch.checkNow();
      await watch.checkNow();
      final run = watch.checkNow();
      await started.future;
      for (var i = 0; i < 10; i++) {
        expect(watch.checkNow(fresh: true), same(run));
      }
      expect(ages, hasLength(3));
      previous.complete(false);
      await run;
      expect(reports, isEmpty);
      expect(activeChecks, 3);
      expect(ages, [
        watch.interval,
        watch.interval,
        watch.interval,
        Duration.zero,
      ]);
    },
  );

  test('a reset during an old line lookup retries even if it fails', () async {
    final lookup = Completer<List<VpsWatchedLine>?>();
    final started = Completer<void>();
    final ages = <Duration>[];
    var calls = 0;
    final watch = VpsLineWatch(
      lines: () async {
        if (++calls > 1) return [line];
        started.complete();
        return lookup.future;
      },
      probe: (_, age) async {
        ages.add(age);
        return true;
      },
      report: (_, _) async => true,
    );
    addTearDown(watch.dispose);
    final run = watch.checkNow(fresh: true);
    await started.future;
    expect(watch.checkNow(fresh: true), same(run));
    lookup.completeError(StateError('previous network'));
    await run;
    expect(ages, [Duration.zero]);
    await watch.checkNow();
    expect(ages.last, watch.interval);
  });

  test('an idle reset waits for traffic before using a fresh probe', () async {
    final ages = <Duration>[];
    var active = false;
    final watch = VpsLineWatch(
      active: () async => active,
      lines: () async => [line],
      probe: (_, age) async {
        ages.add(age);
        return true;
      },
      report: (_, _) async => true,
    );
    addTearDown(watch.dispose);
    await watch.checkNow(fresh: true);
    await watch.checkNow();
    expect(ages, isEmpty);
    active = true;
    await watch.checkNow();
    await watch.checkNow();
    expect(ages, [Duration.zero, watch.interval]);
  });

  test('a reset queued behind a probe cannot revive a closed watch', () async {
    final previous = Completer<bool>();
    final started = Completer<void>();
    var calls = 0;
    final watch = VpsLineWatch(
      lines: () async => [line],
      probe: (_, _) async {
        calls++;
        started.complete();
        return previous.future;
      },
      report: (_, _) async => true,
    );
    final run = watch.checkNow();
    await started.future;
    expect(watch.checkNow(fresh: true), same(run));
    watch.dispose();
    previous.complete(false);
    await run;
    expect(calls, 1);
  });

  test('different subscriptions never share a failure threshold', () async {
    var reports = 0;
    VpsLineWatch make() => VpsLineWatch(
      lines: () async => [line],
      probe: (_, _) async => false,
      report: (_, _) async {
        reports++;
        return true;
      },
    );
    final first = make();
    await first.checkNow();
    await first.checkNow();
    first.dispose();
    final second = make();
    addTearDown(second.dispose);
    await second.checkNow();
    expect(reports, 0);
    await second.checkNow();
    await second.checkNow();
    expect(reports, 1);
  });

  test('same server and protocol counts one observation per scan', () async {
    var healthy = true;
    var reports = 0;
    final watch = VpsLineWatch(
      lines: () async => [
        line,
        const VpsWatchedLine(
          name: 'A-other-port',
          kind: 'tuic',
          host: 'a.invalid',
          testUrl: 'https://probe.invalid',
        ),
      ],
      probe: (node, _) async => healthy && node.name == 'A-other-port',
      report: (_, _) async {
        reports++;
        return true;
      },
    );
    addTearDown(watch.dispose);
    for (var i = 0; i < 4; i++) {
      await watch.checkNow();
    }
    expect(reports, 0);
    healthy = false;
    await watch.checkNow();
    await watch.checkNow();
    expect(reports, 0);
    await watch.checkNow();
    expect(reports, 1);
  });

  test('a probe exception does not starve later servers', () async {
    const later = VpsWatchedLine(
      name: 'B',
      kind: 'tuic',
      host: 'b.invalid',
      testUrl: 'https://probe.invalid',
    );
    final reports = <String>[];
    final watch = VpsLineWatch(
      lines: () async => [line, later],
      probe: (node, _) async {
        if (node.name == line.name) throw StateError('no Core response');
        return false;
      },
      report: (node, _) async {
        reports.add(node.host);
        return true;
      },
    );
    addTearDown(watch.dispose);
    for (var i = 0; i < 3; i++) {
      await watch.checkNow();
    }
    expect(reports, ['b.invalid']);
  });

  test('a round asks the core for checks no older than one round', () async {
    final ages = <Duration>[];
    final watch = VpsLineWatch(
      interval: const Duration(minutes: 4),
      lines: () async => [line],
      probe: (_, maxAge) async {
        ages.add(maxAge);
        return true;
      },
      report: (_, _) async => true,
    );
    addTearDown(watch.dispose);
    await watch.checkNow();
    await watch.checkNow(fresh: true);
    expect(ages, [const Duration(minutes: 4), Duration.zero]);
  });

  test('an idle round neither probes nor counts toward a report', () async {
    var active = false;
    var probes = 0;
    var reports = 0;
    final watch = VpsLineWatch(
      lines: () async => [line],
      active: () async => active,
      probe: (_, _) async {
        probes++;
        return false;
      },
      report: (_, _) async {
        reports++;
        return true;
      },
    );
    addTearDown(watch.dispose);
    for (var i = 0; i < 3; i++) {
      await watch.checkNow();
    }
    expect(probes, 0);
    active = true;
    await watch.checkNow();
    await watch.checkNow();
    expect(reports, 0);
    active = false;
    await watch.checkNow(fresh: true);
    expect(probes, 2);
    active = true;
    await watch.checkNow();
    expect(reports, 1);
  });
}
