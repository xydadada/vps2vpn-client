import 'dart:async';

import 'package:fl_clash/common/network_reset.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<NetworkResetRequest> requests;
  late NetworkResetTrigger trigger;

  setUp(() {
    requests = [];
    trigger = NetworkResetTrigger(
      onReset: (request) {
        requests.add(request);
        return NetworkResetOutcome.applied;
      },
    );
  });

  tearDown(() => trigger.dispose());

  bool report(String defaultInterface, {bool resumed = false}) {
    return trigger.report(resumed: resumed, defaultInterface: defaultInterface);
  }

  int resets() => requests.length;

  testWidgets('the first report only learns the default interface', (
    tester,
  ) async {
    expect(report('wifi'), isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(resets(), 0);
  });

  testWidgets('churn on the same default interface does not reset', (
    tester,
  ) async {
    report('wifi');
    expect(report('wifi'), isFalse);
    expect(report('wifi'), isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(resets(), 0);
  });

  testWidgets('a move of the default interface resets once it settles', (
    tester,
  ) async {
    report('wifi');
    expect(report('ethernet'), isTrue);
    await tester.pump(const Duration(milliseconds: 1900));
    expect(resets(), 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(resets(), 1);
    await tester.pump(const Duration(seconds: 10));
    expect(resets(), 1);
    expect(trigger.hasDebt, isFalse);
  });

  testWidgets('losing the network waits for the one that comes back', (
    tester,
  ) async {
    report('wifi');
    expect(report(''), isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(resets(), 0);
    expect(report('wifi'), isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(resets(), 1);
  });

  testWidgets('a wake resets even on the same network', (tester) async {
    expect(report('wifi', resumed: true), isTrue);
    await tester.pump(const Duration(seconds: 3));
    expect(resets(), 1);
  });

  testWidgets('a wake and the reconnect after it reset once', (tester) async {
    report('wifi');
    report('wifi', resumed: true);
    await tester.pump(const Duration(seconds: 1));
    report('');
    await tester.pump(const Duration(seconds: 1));
    report('wifi');
    await tester.pump(const Duration(seconds: 1));
    expect(resets(), 0);
    await tester.pump(const Duration(seconds: 2));
    expect(resets(), 1);
    await tester.pump(const Duration(seconds: 10));
    expect(resets(), 1);
  });

  testWidgets('a burst that never goes quiet resets at the cap', (
    tester,
  ) async {
    report('a');
    for (var i = 0; i < 9; i++) {
      report(i.isEven ? 'b' : 'a');
      await tester.pump(const Duration(seconds: 1));
    }
    expect(resets(), 1);
    expect(trigger.isPending, isTrue);
    trigger.dispose();
  });

  testWidgets('dispose drops a pending reset', (tester) async {
    report('wifi', resumed: true);
    trigger.dispose();
    await tester.pump(const Duration(seconds: 10));
    expect(resets(), 0);
  });

  testWidgets('a request carries its generation and the Core seen then', (
    tester,
  ) async {
    var core = 'A';
    final seen = <NetworkResetRequest>[];
    final tagged = NetworkResetTrigger(
      session: () => core,
      onReset: (request) {
        seen.add(request);
        return NetworkResetOutcome.applied;
      },
    );
    addTearDown(tagged.dispose);
    tagged.report(resumed: false, defaultInterface: 'wifi');
    tagged.report(resumed: false, defaultInterface: 'ethernet');
    await tester.pump(const Duration(seconds: 3));
    core = 'B';
    tagged.report(resumed: true, defaultInterface: 'ethernet');
    await tester.pump(const Duration(seconds: 3));
    expect(seen.map((r) => r.generation), [1, 2]);
    expect(seen.map((r) => r.session), ['A', 'B']);
    expect(seen.map((r) => r.host).toSet(), hasLength(1));
  });

  group('outcomes (#227)', () {
    late List<FutureOr<NetworkResetOutcome> Function()> answers;
    late NetworkResetTrigger driven;

    setUp(() {
      answers = [];
      requests = [];
      driven = NetworkResetTrigger(
        onReset: (request) {
          requests.add(request);
          return answers.isEmpty
              ? NetworkResetOutcome.applied
              : answers.removeAt(0)();
        },
      );
    });

    tearDown(() => driven.dispose());

    void move(String to, {bool resumed = false}) {
      driven.report(resumed: resumed, defaultInterface: to);
    }

    testWidgets('a reset that may not have happened is sent again', (
      tester,
    ) async {
      answers.add(() => NetworkResetOutcome.retry);
      move('wifi');
      move('ethernet');
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(1));
      expect(driven.hasDebt, isTrue);
      // Same-interface churn alone would not ask again; the debt does.
      move('ethernet');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(2));
      expect(requests.last.generation, requests.first.generation);
      expect(driven.hasDebt, isFalse);
    });

    testWidgets('a reset that throws is sent again and does not escape', (
      tester,
    ) async {
      answers.add(() => throw StateError('core gone'));
      move('wifi', resumed: true);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(requests, hasLength(2));
      expect(driven.hasDebt, isFalse);
    });

    testWidgets('retries back off and then give up until the next change', (
      tester,
    ) async {
      answers.addAll(List.filled(10, () => NetworkResetOutcome.retry));
      move('wifi', resumed: true);
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(1));
      await tester.pump(const Duration(milliseconds: 999));
      expect(requests, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(requests, hasLength(2));
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(3));
      await tester.pump(const Duration(seconds: 4));
      expect(requests, hasLength(4));
      expect(driven.hasDebt, isFalse);
      await tester.pump(const Duration(minutes: 1));
      expect(requests, hasLength(4));

      // A new change gets its own budget.
      move('ethernet');
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(5));
      expect(requests.last.generation, 2);
      await tester.pump(const Duration(seconds: 1));
      expect(requests, hasLength(6));
      driven.dispose();
    });

    testWidgets('a stopped proxy or a newer Core is not retried', (
      tester,
    ) async {
      answers.add(() => NetworkResetOutcome.skipped);
      move('wifi', resumed: true);
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(1));
      expect(driven.hasDebt, isFalse);
      await tester.pump(const Duration(seconds: 30));
      expect(requests, hasLength(1));
    });

    testWidgets('one reset at a time; changes during it send only the latest', (
      tester,
    ) async {
      final slow = Completer<NetworkResetOutcome>();
      answers.add(() => slow.future);
      move('wifi');
      move('ethernet');
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(1));
      expect(driven.isRunning, isTrue);

      // Two more moves settle while the first reset is still out.
      move('wifi');
      await tester.pump(const Duration(seconds: 3));
      move('ethernet');
      await tester.pump(const Duration(seconds: 9));
      expect(requests, hasLength(1));

      slow.complete(NetworkResetOutcome.applied);
      await tester.pump();
      expect(requests, hasLength(2));
      expect(requests.last.generation, 3);
      expect(driven.hasDebt, isFalse);
    });

    testWidgets('an old answer does not settle a newer change', (tester) async {
      final slow = Completer<NetworkResetOutcome>();
      answers.add(() => slow.future);
      move('wifi', resumed: true);
      await tester.pump(const Duration(seconds: 2));
      move('ethernet');
      // The newer change's burst is still settling when the old answer lands.
      await tester.pump(const Duration(milliseconds: 500));
      slow.complete(NetworkResetOutcome.applied);
      await tester.pump();
      expect(driven.hasDebt, isTrue);
      expect(requests, hasLength(1));
      await tester.pump(const Duration(seconds: 2));
      expect(requests, hasLength(2));
      expect(requests.last.generation, 2);
      expect(driven.hasDebt, isFalse);
    });

    testWidgets('a failed old request yields to the newer change', (
      tester,
    ) async {
      final slow = Completer<NetworkResetOutcome>();
      answers.add(() => slow.future);
      move('wifi', resumed: true);
      await tester.pump(const Duration(seconds: 2));
      move('ethernet');
      await tester.pump(const Duration(seconds: 2));
      slow.complete(NetworkResetOutcome.retry);
      await tester.pump();
      expect(requests, hasLength(2));
      expect(requests.last.generation, 2);
      await tester.pump(const Duration(seconds: 10));
      expect(requests, hasLength(2));
    });

    testWidgets('dispose drops a pending retry and ignores a late answer', (
      tester,
    ) async {
      final slow = Completer<NetworkResetOutcome>();
      answers.add(() => slow.future);
      move('wifi', resumed: true);
      await tester.pump(const Duration(seconds: 2));
      driven.dispose();
      slow.complete(NetworkResetOutcome.retry);
      await tester.pump(const Duration(seconds: 30));
      expect(requests, hasLength(1));
    });
  });
}
