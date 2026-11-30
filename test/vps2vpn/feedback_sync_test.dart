import 'dart:async';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/feedback.dart';
import 'package:fl_clash/vps2vpn/feedback_unread.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _Outbox extends VpsFeedbackOutbox {
  int flushes = 0;
  @override
  List<VpsFeedbackDraft> build() => [];
  @override
  Future<void> flush(
    void Function(VpsFeedbackDraft draft, VpsFeedbackAnswer answer) told, [
    VpsFeedbackPost? post,
  ]) async {
    flushes++;
  }
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
}

void main() {
  testWidgets('previousData from A cannot notify or flush as B while B loads', (
    tester,
  ) async {
    const a = Profile(
      id: 1,
      type: ProfileType.url,
      url: 'https://example.com/s/REDACTED_A',
      autoUpdateDuration: Duration.zero,
    );
    final b = a.copyWith(id: 2, url: 'https://example.com/s/REDACTED_B');
    const memberA = VpsMemberResult(
      member: VpsMember(
        name: 'A',
        enabled: true,
        feedback: true,
        feedbackUnread: 1,
      ),
    );
    const memberB = VpsMemberResult(
      member: VpsMember(
        name: 'B',
        enabled: true,
        feedback: true,
        feedbackUnread: 2,
      ),
    );
    final wait = Completer<VpsMemberResult?>();
    final replies = <int, Future<VpsMemberResult?>>{
      1: Future.value(memberA),
      2: wait.future,
    };
    final saved = <String, String>{};
    final notices = VpsFeedbackUnread(
      load: (key) async => saved[key],
      save: (key, value) async => saved[key] = value,
    );
    final outbox = _Outbox();
    final c = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([a, b])),
        currentProfileIdProvider.overrideWithBuild((_, _) => 1),
        vpsMemberProvider.overrideWith((ref) {
          final id = ref.watch(currentProfileProvider.select((p) => p?.id));
          return replies[id];
        }),
        vpsFeedbackOutboxProvider.overrideWith(() => outbox),
        vpsFeedbackSyncProvider.overrideWith(
          (ref) => vpsSynchronizeFeedback(ref, notices: notices),
        ),
      ],
    );
    addTearDown(c.dispose);
    globalState.container = c;
    final messages = <String>[];
    final printBefore = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message?.startsWith('[APP] banner: ') ?? false) {
        messages.add(message!);
      }
    };
    addTearDown(() => debugPrint = printBefore);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const TestApp(locale: Locale('en'), child: SizedBox()),
      ),
    );
    final subscription = c.listen(vpsFeedbackSyncProvider, (_, _) {});
    addTearDown(subscription.close);
    await _flush(tester);
    expect(messages, hasLength(1));
    expect(outbox.flushes, 1);
    expect(saved, {vpsFeedbackUnreadKey(a.id, a.url): '1'});

    c.read(currentProfileIdProvider.notifier).value = 2;
    await _flush(tester);
    final loading = c.read(vpsMemberProvider);
    expect(loading.isLoading, isTrue);
    expect(loading.value?.member?.name, 'A');
    expect(messages, hasLength(1));
    expect(outbox.flushes, 1);
    expect(saved.containsKey(vpsFeedbackUnreadKey(b.id, b.url)), isFalse);

    wait.complete(memberB);
    await _flush(tester);
    expect(messages, hasLength(2));
    expect(outbox.flushes, 2);
    expect(saved[vpsFeedbackUnreadKey(b.id, b.url)], '2');

    final failed = Completer<VpsMemberResult?>();
    replies[2] = failed.future;
    c.invalidate(vpsMemberProvider);
    await _flush(tester);
    failed.completeError(StateError('fixture failure'));
    await _flush(tester);
    expect(c.read(vpsMemberProvider).hasError, isTrue);
    expect(messages, hasLength(2));
    expect(outbox.flushes, 2);
    expect(tester.takeException(), isNull);
  });
}
