import 'dart:async';

import 'package:fl_clash/vps2vpn/feedback_unread.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const source = 'https://example.com/s/REDACTED';
  final a = vpsFeedbackUnreadKey(1, source);
  final b = vpsFeedbackUnreadKey(2, source);

  test(
    'keys distinguish profiles and credential changes without storing URLs',
    () {
      expect(a, isNot(b));
      expect(a, isNot(vpsFeedbackUnreadKey(1, '$source-new')));
      expect(a, isNot(contains('REDACTED')));
      expect(a, isNot(contains('example.com')));
    },
  );

  test(
    'same counts on two subscriptions are each told once across restarts',
    () async {
      final saved = <String, String>{'ToldUnread': '99'};
      var shown = 0;
      VpsFeedbackUnread notices() => VpsFeedbackUnread(
        load: (key) async => saved[key],
        save: (key, value) async => saved[key] = value,
      );
      Future<void> observe(VpsFeedbackUnread tracker, String key, int count) =>
          tracker.observe(
            key: key,
            unread: count,
            isCurrent: () => true,
            show: () {
              shown++;
              return true;
            },
          );
      final first = notices();
      await observe(first, a, 2);
      await observe(first, b, 2);
      await observe(first, a, 2);
      expect(shown, 2);
      final restarted = notices();
      await observe(restarted, a, 2);
      await observe(restarted, b, 2);
      expect(shown, 2);
      await observe(restarted, a, 0);
      await observe(restarted, a, 1);
      expect(shown, 3);
    },
  );

  test('missing UI does not acknowledge an unseen reply', () async {
    final saved = <String, String>{};
    final tracker = VpsFeedbackUnread(
      load: (key) async => saved[key],
      save: (key, value) async => saved[key] = value,
    );
    await tracker.observe(
      key: a,
      unread: 2,
      isCurrent: () => true,
      show: () => false,
    );
    expect(saved, isEmpty);
    var shown = 0;
    await tracker.observe(
      key: a,
      unread: 2,
      isCurrent: () => true,
      show: () {
        shown++;
        return true;
      },
    );
    expect(shown, 1);
    expect(saved[a], '2');
  });

  test(
    'a late read after a source change cannot notify or acknowledge',
    () async {
      final gate = Completer<String?>();
      var current = true;
      final saved = <String, String>{};
      final tracker = VpsFeedbackUnread(
        load: (_) => gate.future,
        save: (key, value) async => saved[key] = value,
      );
      final pending = tracker.observe(
        key: a,
        unread: 1,
        isCurrent: () => current,
        show: () => throw StateError('stale notice'),
      );
      await Future<void>.delayed(Duration.zero);
      current = false;
      gate.complete('0');
      await pending;
      expect(saved, isEmpty);
    },
  );

  test('overlapping checks serialize initialization and storage', () async {
    final gate = Completer<String?>();
    var reads = 0;
    var shown = 0;
    final saved = <int>[];
    final tracker = VpsFeedbackUnread(
      load: (_) {
        reads++;
        return gate.future;
      },
      save: (_, value) async => saved.add(int.parse(value)),
    );
    Future<void> observe(int unread) => tracker.observe(
      key: a,
      unread: unread,
      isCurrent: () => true,
      show: () {
        shown++;
        return true;
      },
    );
    final first = observe(1);
    final duplicate = observe(1);
    final next = observe(2);
    gate.complete('0');
    await Future.wait([first, duplicate, next]);
    expect(reads, 1);
    expect(shown, 2);
    expect(saved, [1, 2]);
  });

  test('storage failure does not poison later subscriptions', () async {
    var shown = 0;
    final tracker = VpsFeedbackUnread(
      load: (_) async => null,
      save: (key, _) async {
        if (key == a) throw StateError('disk failure');
      },
    );
    Future<void> observe(String key) => tracker.observe(
      key: key,
      unread: 1,
      isCurrent: () => true,
      show: () {
        shown++;
        return true;
      },
    );
    await expectLater(observe(a), throwsStateError);
    await observe(a);
    await observe(b);
    expect(shown, 2);
  });

  group('replies named by the panel (#313)', () {
    late Map<String, String> saved;
    late int shown;
    late VpsFeedbackUnread tracker;
    var showWorks = true;

    Future<void> observe(int count, List<String>? replies) => tracker.observe(
      key: a,
      unread: count,
      replies: replies,
      isCurrent: () => true,
      show: () {
        if (!showWorks) return false;
        shown++;
        return true;
      },
    );

    setUp(() {
      saved = {};
      shown = 0;
      showWorks = true;
      tracker = VpsFeedbackUnread(
        load: (key) async => saved[key],
        save: (key, value) async => saved[key] = value,
      );
    });

    test('one reply read and another written is told at the same count', () async {
      await observe(1, ['1:100']);
      expect(shown, 1);
      await observe(1, ['2:200']);
      expect(shown, 2);
      await observe(1, ['2:200']);
      expect(shown, 2);
    });

    test('a new reply is told even when the count falls', () async {
      await observe(3, ['3:300', '2:200', '1:100']);
      await observe(2, ['4:400', '3:300']);
      expect(shown, 2);
      await observe(1, ['4:400']);
      expect(shown, 2);
    });

    test('a newer answer to the same feedback is news', () async {
      await observe(1, ['1:100']);
      await observe(1, ['1:101']);
      expect(shown, 2);
    });

    test('an upgrade from a stored count does not repeat the old banner', () async {
      saved[a] = '1';
      await observe(1, ['1:100']);
      expect(shown, 0);
      expect(saved[a], '1|1:100');
      await observe(1, ['2:200']);
      expect(shown, 1);
    });

    test('a failed banner is retried and the receipt survives a restart', () async {
      showWorks = false;
      await observe(1, ['1:100']);
      expect(saved, isEmpty);
      showWorks = true;
      await observe(1, ['1:100']);
      expect(shown, 1);
      tracker = VpsFeedbackUnread(
        load: (key) async => saved[key],
        save: (key, value) async => saved[key] = value,
      );
      await observe(1, ['1:100']);
      expect(shown, 1);
    });
  });
}
