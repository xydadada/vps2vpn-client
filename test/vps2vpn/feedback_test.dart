import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/feedback.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

VpsFeedbackAnswer _answer(VpsFeedbackOutcome outcome) =>
    (outcome: outcome, id: null, retryAfter: null);

void main() {
  testWidgets('a previous account cannot enable feedback while reloading', (
    tester,
  ) async {
    final pending = Completer<VpsMemberResult?>();
    var reloading = false;
    bool? open;
    final container = ProviderContainer(
      overrides: [
        currentProfileProvider.overrideWithValue(
          Profile.normal(url: 'https://provider.example/s/TestToken0123456789'),
        ),
        vpsMemberProvider.overrideWith((ref) async {
          if (reloading) return pending.future;
          return const VpsMemberResult(
            member: VpsMember(name: 'A', enabled: true, feedback: true),
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, child) {
            ref.watch(vpsMemberProvider);
            open = vpsFeedbackOpen(ref);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pump();
    expect(open, isTrue);
    reloading = true;
    container.invalidate(vpsMemberProvider);
    await tester.pump();
    expect(container.read(vpsMemberProvider).value?.member?.feedback, isTrue);
    expect(open, isFalse);
    pending.complete(null);
    await tester.pump();
    expect(open, isFalse);
  });

  testWidgets('feedback needs the panel to advertise the feature', (
    tester,
  ) async {
    for (final result in <VpsMemberResult?>[
      null,
      const VpsMemberResult(problem: VpsPanelProblem.unreachable),
      const VpsMemberResult(member: VpsMember(name: 'A', enabled: true)),
      const VpsMemberResult(
        member: VpsMember(name: 'A', enabled: true, feedback: true),
      ),
    ]) {
      bool? open;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            currentProfileProvider.overrideWithValue(
              Profile.normal(
                url: 'https://provider.example/s/TestToken0123456789',
              ),
            ),
            vpsMemberProvider.overrideWith((ref) async => result),
          ],
          child: Consumer(
            builder: (context, ref, child) {
              ref.watch(vpsMemberProvider);
              open = vpsFeedbackOpen(ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pump();
      expect(open, result?.member?.feedback == true);
    }
  });

  testWidgets(
    'legacy Wi-Fi log entries are omitted before feedback serialization',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(logsProvider.notifier)
        ..add(Log.app('[APP] Wi-fi SSID: REDACTED 网络\nREDACTED_SECOND_LINE'))
        ..add(Log.app('[APP] Normal diagnostic'));
      late Map<String, Object?> body;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (_, ref, _) {
              body = vpsFeedbackBody(
                text: '',
                client: {},
                log: vpsFeedbackLog(ref),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      for (final text in [jsonEncode(body), vpsFeedbackText(body)]) {
        expect(text, contains('Normal diagnostic'));
        expect(text, contains('Wi-Fi name omitted'));
        expect(text, isNot(contains('REDACTED')));
        expect(text, isNot(contains('网络')));
      }
    },
  );

  group('masking', () {
    test('links, secrets, UUIDs and addresses are masked', () {
      final masked = vpsMaskSecrets(
        'sub https://panel.example.com:8443/s/AbCdEf0123456789xyz/api/me\n'
        'uuid 0b8e3c5a-1f2d-4c3b-9a8e-7d6c5b4a3f2e\n'
        'password: hunter2 "token":"t0k3n" pass=abc&x=1\n'
        'dial 203.0.113.45:443 and [2001:db8:85a3::8a2e:370:7334]:443\n'
        'key Zm9vYmFyYmF6cXV4MTIzNDU2Nzg5MGFiY2RlZg==\n'
        '21:30:05 ConstrainedInternetAccess v1.0.30',
      );
      expect(masked, contains('/s/***/api/me'));
      expect(masked, isNot(contains('AbCdEf0123456789xyz')));
      expect(masked, contains('uuid <uuid>'));
      expect(masked, isNot(contains('hunter2')));
      expect(masked, isNot(contains('t0k3n')));
      expect(masked, isNot(contains('abc&')));
      expect(masked, contains('203.0.x.x:443'));
      expect(masked, isNot(contains('370:7334')));
      expect(masked, contains('2001:db8:x:x'));
      expect(masked, contains('<redacted>'));
      expect(masked, contains('21:30:05 ConstrainedInternetAccess v1.0.30'));
    });

    test('quoted secrets, link credentials and auth headers are masked', () {
      final masked = vpsMaskSecrets(
        'password: "two words"\n'
        "pass='single quoted'\n"
        'password="escaped \\"quote\\" secret"\n'
        'Authorization: Bearer short-token\n'
        'Proxy-Authorization: Basic YWJjOmRlZg==\n'
        '{"Authorization":"Bearer json-token"}\n'
        'https://alice:short-pass@panel.example.com/sub\n'
        'socks5://bob:p%40ss@192.0.2.10:1080\n'
        'connected to https://status.example/path',
      );
      for (final secret in [
        'two words',
        'single quoted',
        'escaped',
        'quote',
        'short-token',
        'YWJjOmRlZg==',
        'json-token',
        'alice',
        'short-pass',
        'bob',
        'p%40ss',
      ]) {
        expect(masked, isNot(contains(secret)), reason: secret);
      }
      expect(masked, contains('https://***@panel.example.com/sub'));
      expect(masked, contains('socks5://***@192.0.x.x:1080'));
      expect(masked, contains('connected to https://status.example/path'));
    });

    test('what is copied for another provider is masked too', () {
      final body = vpsFeedbackBody(
        text: 'no line from 198.51.100.7',
        client: {'version': '1.0.31', 'platform': 'windows'},
        steps: const [(id: 'dns', ok: false, detail: 'via 192.0.2.53')],
        log: 'dial 192.0.2.10 failed',
      );
      final text = vpsFeedbackText(body);
      for (final ip in ['198.51.100.7', '192.0.2.53', '192.0.2.10']) {
        expect(text, isNot(contains(ip)));
      }
      expect(text, contains('FAIL dns'));
    });
  });

  test('the body keeps to what the panel takes', () {
    final body = vpsFeedbackBody(
      text: '  ',
      client: {
        'version': '1.0.31',
        'platform': 'windows',
        'os': 'x' * 100,
        'Bad-Key': 'dropped',
      },
      log: [for (var i = 0; i < 4000; i++) 'line $i ${'y' * 40}'].join('\n'),
    );
    expect(body.containsKey('text'), isFalse);
    expect(body.containsKey('diagnosis'), isFalse);
    final client = body['client']! as Map;
    expect(client.keys, ['version', 'platform', 'os']);
    expect((client['os']! as String).length, 64);
    final log = body['log']! as String;
    expect(utf8.encode(log).length, lessThanOrEqualTo(60 * 1024));
    expect(log, startsWith('line '));
    expect(log, endsWith('line 3999 ${'y' * 40}'));
  });

  test("the panel's answers", () {
    expect(vpsFeedbackAnswer(200, '{"ok":true,"id":12}').id, 12);
    expect(
      vpsFeedbackAnswer(200, '{"ok":true,"id":12}').outcome,
      VpsFeedbackOutcome.sent,
    );
    final limited = vpsFeedbackAnswer(
      429,
      '{"code":"rate_limited"}',
      retry: '95',
    );
    expect(limited.outcome, VpsFeedbackOutcome.rateLimited);
    expect(limited.retryAfter, const Duration(seconds: 95));
    expect(vpsFeedbackAnswer(429, '').retryAfter, const Duration(minutes: 2));
    expect(
      vpsFeedbackAnswer(503, '{"code":"feature_off"}').outcome,
      VpsFeedbackOutcome.featureOff,
    );
    expect(
      vpsFeedbackAnswer(503, 'Service Unavailable').outcome,
      VpsFeedbackOutcome.unreachable,
    );
    expect(
      vpsFeedbackAnswer(404, 'not found').outcome,
      VpsFeedbackOutcome.linkWrong,
    );
    expect(
      vpsFeedbackAnswer(413, '{"code":"too_large"}').outcome,
      VpsFeedbackOutcome.tooLarge,
    );
    expect(
      vpsFeedbackAnswer(400, '{"code":"bad_request"}').outcome,
      VpsFeedbackOutcome.rejected,
    );
  });

  test('peek flags distinguish read replies from older panel responses', () {
    final items = VpsFeedbackItem.listFromJson({
      'items': [
        {'id': 1, 'unread': true},
        {'id': 2, 'unread': false},
        {'id': 3},
        {'id': 4, 'unread': 'unknown'},
      ],
    })!;
    expect(items.map((item) => item.unread), [true, false, null, null]);
  });

  test('the member says whether feedback is on and what is unread', () {
    final on = VpsMember.fromJson({
      'features': {'feedback': true},
      'feedback_unread': 2,
      'feedback_replies': ['7:1700000001', 'bad', 3, '5:1700000000'],
    });
    expect(on.feedback, isTrue);
    expect(on.feedbackUnread, 2);
    expect(on.feedbackReplies, ['7:1700000001', '5:1700000000']);
    final off = VpsMember.fromJson({'feedback_unread': 'x'});
    expect(off.feedback, isFalse);
    expect(off.feedbackUnread, 0);
    expect(off.feedbackReplies, isNull);
  });

  group('outbox', () {
    late String? stored;
    late ProviderContainer container;
    final base = Uri.parse('https://panel.example.com/s/token/api/');

    setUp(() {
      stored = null;
      vpsFeedbackLoad = () async => stored;
      vpsFeedbackSave = (value) async => stored = value;
      container = ProviderContainer();
    });
    tearDown(() => container.dispose());

    test(
      'a note that cannot go waits, and goes once the panel answers',
      () async {
        final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
        final first = await outbox.send(base, {
          'text': 'no line',
        }, (_, _) async => _answer(VpsFeedbackOutcome.unreachable));
        expect(first.outcome, VpsFeedbackOutcome.unreachable);
        expect(container.read(vpsFeedbackOutboxProvider), hasLength(1));
        expect(stored, contains('no line'));

        final restarted = ProviderContainer();
        addTearDown(restarted.dispose);
        final sent = <String>[];
        final told = <VpsFeedbackOutcome>[];
        await restarted.read(vpsFeedbackOutboxProvider.notifier).flush(
          (_, answer) => told.add(answer.outcome),
          (url, body) async {
            sent.add('$url ${body['text']}');
            return (outcome: VpsFeedbackOutcome.sent, id: 7, retryAfter: null);
          },
        );
        expect(sent, ['$base no line']);
        expect(told, [VpsFeedbackOutcome.sent]);
        expect(restarted.read(vpsFeedbackOutboxProvider), isEmpty);
        expect(jsonDecode(stored!), isEmpty);
      },
    );

    test('a note that could not be saved is not claimed as kept', () async {
      vpsFeedbackSave = (_) async => throw const FileSystemException('full');
      final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
      final answer = await outbox.send(base, {
        'text': 'disk full',
      }, (_, _) async => _answer(VpsFeedbackOutcome.unreachable));
      expect(answer.outcome, VpsFeedbackOutcome.unreachable);
      expect(outbox.lastKept, isFalse);
      expect(container.read(vpsFeedbackOutboxProvider), isEmpty);

      vpsFeedbackSave = (value) async => stored = value;
      await outbox.send(base, {
        'text': 'later',
      }, (_, _) async => _answer(VpsFeedbackOutcome.unreachable));
      expect(outbox.lastKept, isTrue);
      expect(container.read(vpsFeedbackOutboxProvider), hasLength(1));
    });

    test('a full outbox keeps no more and says so (#300)', () async {
      final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
      Future<void> queue(String text) => outbox.send(base, {
        'text': text,
      }, (_, _) async => _answer(VpsFeedbackOutcome.unreachable));
      for (var i = 0; i < vpsFeedbackOutboxMax; i++) {
        await queue('note $i');
        expect(outbox.lastKept, isTrue);
      }
      await queue('one too many');
      expect(outbox.lastKept, isFalse);
      expect(outbox.lastFull, isTrue);
      expect(
        container.read(vpsFeedbackOutboxProvider),
        hasLength(vpsFeedbackOutboxMax),
      );
      expect(stored, isNot(contains('one too many')));

      await container
          .read(vpsFeedbackOutboxProvider.notifier)
          .discard(container.read(vpsFeedbackOutboxProvider).first);
      await queue('x' * (vpsFeedbackOutboxBytes + 1));
      expect(outbox.lastFull, isTrue, reason: 'bytes count too');
      await queue('fits');
      expect(outbox.lastKept, isTrue);
    });

    test('a rate limit or a dead network keeps the note waiting', () async {
      final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
      await outbox.send(base, {
        'text': 'a',
      }, (_, _) async => _answer(VpsFeedbackOutcome.unreachable));
      for (final outcome in [
        VpsFeedbackOutcome.rateLimited,
        VpsFeedbackOutcome.unreachable,
      ]) {
        await outbox.flush(
          (_, _) => fail('nothing was sent'),
          (_, _) async => _answer(outcome),
        );
        expect(container.read(vpsFeedbackOutboxProvider), hasLength(1));
      }
    });

    test('an answer other than unreachable is not queued', () async {
      final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
      for (final outcome in [
        VpsFeedbackOutcome.rateLimited,
        VpsFeedbackOutcome.featureOff,
        VpsFeedbackOutcome.tooLarge,
      ]) {
        await outbox.send(base, {
          'text': 'a',
        }, (_, _) async => _answer(outcome));
      }
      expect(container.read(vpsFeedbackOutboxProvider), isEmpty);
    });

    test(
      'a saved note the server refused is kept for the user and told',
      () async {
        final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
        await outbox.send(base, {
          'text': 'a',
        }, (_, _) async => _answer(VpsFeedbackOutcome.unreachable));
        final told = <VpsFeedbackOutcome>[];
        await outbox.flush(
          (_, answer) => told.add(answer.outcome),
          (_, _) async => _answer(VpsFeedbackOutcome.featureOff),
        );
        expect(told, [VpsFeedbackOutcome.featureOff]);
        final [kept] = container.read(vpsFeedbackOutboxProvider);
        expect((kept.refused, kept.text), (true, 'a'));
        expect(jsonDecode(stored!), [containsPair('refused', true)]);
        // not sent again by itself
        await outbox.flush(
          (_, _) => fail('a refused note is not retried'),
          (_, _) async => fail('a refused note is not retried'),
        );
        // the dialog offers it again, and drops it once dealt with
        final offered = await outbox.refusedFor(base);
        expect(offered?.text, 'a');
        await outbox.discard(offered!);
        expect(container.read(vpsFeedbackOutboxProvider), isEmpty);
        expect(await outbox.refusedFor(base), isNull);
      },
    );

    test(
      'a retried note carries the request_id it was first sent with',
      () async {
        final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
        final ids = <Object?>[];
        await outbox.send(base, {'text': 'a'}, (_, body) async {
          ids.add(body['request_id']);
          return _answer(VpsFeedbackOutcome.unreachable);
        });
        final restarted = ProviderContainer();
        addTearDown(restarted.dispose);
        await restarted.read(vpsFeedbackOutboxProvider.notifier).flush(
          (_, _) {},
          (_, body) async {
            ids.add(body['request_id']);
            return _answer(VpsFeedbackOutcome.sent);
          },
        );
        expect(ids, hasLength(2));
        expect(ids.first, isA<String>());
        expect(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ).hasMatch(ids.first! as String),
          isTrue,
        );
        expect(ids.last, ids.first);
        expect(vpsFeedbackRequestId(), isNot(vpsFeedbackRequestId()));
      },
    );

    test('loading twice at once keeps what was saved', () async {
      stored = jsonEncode([
        VpsFeedbackDraft(
          base: '$base',
          body: const {'text': 'saved'},
          at: DateTime(2026),
        ).toJson(),
      ]);
      final outbox = container.read(vpsFeedbackOutboxProvider.notifier);
      await Future.wait([outbox.refusedFor(base), outbox.refusedFor(base)]);
      expect(container.read(vpsFeedbackOutboxProvider).map((d) => d.text), [
        'saved',
      ]);
    });
  });
}
