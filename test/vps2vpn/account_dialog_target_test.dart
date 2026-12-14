import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/devices.dart';
import 'package:fl_clash/vps2vpn/feedback.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:prism_ui/prism_ui.dart' show TextButton, TextField;

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';

const _a = Profile(
  id: 1,
  autoUpdateDuration: Duration.zero,
  type: ProfileType.url,
  label: 'Account A',
  url: 'https://a.example.com/s/AAAAAAAAAAAAAAAA',
);
const _b = Profile(
  id: 2,
  autoUpdateDuration: Duration.zero,
  type: ProfileType.url,
  label: 'Account B',
  url: 'https://b.example.com/s/BBBBBBBBBBBBBBBB',
);

class _Profiles extends Profiles {
  Object identity = Object();

  @override
  List<Profile> build() => [_a, _b];

  @override
  Object? sourceIdentity(int id) => identity;
}

class _Selected extends Notifier<Profile?> {
  @override
  Profile? build() => _a;

  void select(Profile? profile) {
    ref.read(currentProfileIdProvider.notifier).value = profile?.id;
    state = profile;
  }
}

final _selected = NotifierProvider<_Selected, Profile?>(_Selected.new);

typedef _Call = ({Uri base, String path, Map<String, Object?>? body});

class _Outbox extends VpsFeedbackOutbox {
  final sent = <Uri>[];
  final notes = <String>[];
  final replyBases = <Uri>[];
  var reply = Completer<List<VpsFeedbackItem>?>();
  final receipts = <int, DateTime?>{};
  final reads = <int>[];

  @override
  Future<bool> seen(
    Uri base,
    List<int> ids, {
    Map<int, DateTime> shownAt = const {},
  }) async {
    reads.addAll(ids);
    for (final id in ids) {
      receipts[id] = shownAt[id];
    }
    return true;
  }

  Completer<VpsFeedbackAnswer>? pendingSend;

  @override
  Future<List<VpsFeedbackItem>?> replies(Uri base, {bool peek = false}) {
    replyBases.add(base);
    return reply.future;
  }

  @override
  Future<VpsFeedbackAnswer> send(
    Uri base,
    Map<String, Object?> body, [
    VpsFeedbackPost? post,
  ]) async {
    sent.add(base);
    notes.add(body['text'] as String? ?? '');
    return pendingSend?.future ??
        Future.value((
          outcome: VpsFeedbackOutcome.rateLimited,
          id: null,
          retryAfter: null,
        ));
  }
}

Future<ProviderContainer> _host(
  WidgetTester tester, {
  required List<_Call> calls,
  _Outbox? outbox,
  Completer<(int, String, String?)>? mutation,
}) async {
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(_Profiles.new),
      currentProfileProvider.overrideWith((ref) => ref.watch(_selected)),
      currentGroupsStateProvider.overrideWithValue(
        const GroupsState(value: []),
      ),
      isStartProvider.overrideWithValue(false),
      vpsMemberProvider.overrideWith(
        (ref) async => const VpsMemberResult(
          member: VpsMember(
            name: 'Example account',
            enabled: true,
            feedback: true,
            feedbackReceipts: true,
            feedbackSeenVersions: true,
            devices: true,
          ),
        ),
      ),
      vpsDeviceCallsProvider.overrideWithValue(
        (base) => (path, {body, headers = const {}}) async {
          calls.add((base: base, path: path, body: body));
          if (body != null && mutation != null) return mutation.future;
          return (
            200,
            jsonEncode({
              'ok': true,
              'devices': [
                {
                  'device_id': 'example-device',
                  'name': 'Example phone',
                  'platform': 'android',
                  'revoked': false,
                },
              ],
            }),
            null,
          );
        },
      ),
      if (outbox != null) vpsFeedbackOutboxProvider.overrideWith(() => outbox),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  container.read(currentProfileIdProvider.notifier).value = _a.id;
  globalState.packageInfo = PackageInfo(
    appName: 'vps2vpn',
    packageName: 'example.client',
    version: '1.0.34',
    buildNumber: '1',
  );
  container
      .read(viewSizeProvider.notifier)
      .update((_) => const Size(1000, 900));
  await container.read(vpsMemberProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const TestApp(locale: Locale('en'), child: HostScaffold()),
    ),
  );
  await tester.pump();
  return container;
}

VpsButton _deviceButton(WidgetTester tester, String label) =>
    tester.widget<VpsButton>(
      find.ancestor(of: find.text(label), matching: find.byType(VpsButton)),
    );

TextButton _dialogButton(WidgetTester tester, String label) =>
    tester.widget<TextButton>(
      find.ancestor(of: find.text(label), matching: find.byType(TextButton)),
    );

void main() {
  final load = vpsDeviceLoad;
  final save = vpsDeviceSave;
  setUp(() {
    vpsResetDeviceId();
    vpsDeviceLoad = (_) async => '00000000-0000-4000-8000-000000000001';
    vpsDeviceSave = (_, _) async {};
  });
  tearDown(() {
    vpsDeviceLoad = load;
    vpsDeviceSave = save;
  });

  for (final next in <Profile?>[_b, _a.copyWith(url: _b.url), null]) {
    testWidgets('device actions stop when the opening profile changes to '
        '${next?.id ?? 'deleted'} / ${next == _b ? 'other' : 'changed'}', (
      tester,
    ) async {
      final calls = <_Call>[];
      final container = await _host(tester, calls: calls);
      final closed = vpsShowDevices();
      await tester.pumpAndSettle();
      final remove = _deviceButton(tester, 'Remove').onTap!;
      container.read(_selected.notifier).select(next);
      remove();
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.body != null), isEmpty);
      expect(find.text('Remove'), findsNothing);
      expect(find.text('Sign out other devices'), findsNothing);
      expect(find.textContaining('subscription changed'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await closed;
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('same-profile device operations retain their target', (
    tester,
  ) async {
    final calls = <_Call>[];
    await _host(tester, calls: calls);
    final closed = vpsShowDevices();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    final writes = calls.where((call) => call.body != null).toList();
    expect(writes, hasLength(1));
    expect(writes.single.base, vpsApiBase(_a.url));
    expect(writes.single.path, 'devices/example-device/revoke');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('switching A to B to A does not revive a stale device callback', (
    tester,
  ) async {
    final calls = <_Call>[];
    final container = await _host(tester, calls: calls);
    final closed = vpsShowDevices();
    await tester.pumpAndSettle();
    final remove = _deviceButton(tester, 'Remove').onTap!;
    container.read(_selected.notifier).select(_b);
    container.read(_selected.notifier).select(_a);
    remove();
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.body != null), isEmpty);
    expect(find.textContaining('subscription changed'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets(
    'a replaced source rejects an otherwise identical device callback',
    (tester) async {
      final calls = <_Call>[];
      final container = await _host(tester, calls: calls);
      final closed = vpsShowDevices();
      await tester.pumpAndSettle();
      final remove = _deviceButton(tester, 'Remove').onTap!;
      (container.read(profilesProvider.notifier) as _Profiles).identity =
          Object();
      remove();
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.body != null), isEmpty);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await closed;
    },
  );

  testWidgets('an unresolved earlier operation has an explicit recovery exit', (
    tester,
  ) async {
    final store = <String, String>{};
    vpsDeviceLoad = (key) async => store[key];
    vpsDeviceSave = (key, value) async => store[key] = value;
    await vpsSaveKickPending((
      profileId: 9,
      oldUrl: _b.url,
      requestId: 'REDACTEDrequestidentifier',
      at: DateTime(2026),
      newUrl: null,
    ));
    final calls = <_Call>[];
    await _host(tester, calls: calls);
    final closed = vpsShowDevices();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recover earlier sign-out'));
    await tester.pumpAndSettle();
    expect(find.textContaining('may have completed'), findsOneWidget);
    expect(await vpsLoadKickPending(), isNotNull);
    await tester.tap(find.text('Recovered; clear record'));
    await tester.pumpAndSettle();
    expect(await vpsLoadKickPending(), isNull);
    expect(find.text('Recover earlier sign-out'), findsNothing);
    expect(calls.where((call) => call.body != null), isEmpty);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('late device completion does not reload a different account', (
    tester,
  ) async {
    final calls = <_Call>[];
    final mutation = Completer<(int, String, String?)>();
    final container = await _host(tester, calls: calls, mutation: mutation);
    final closed = vpsShowDevices();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pump();
    container.read(_selected.notifier).select(_b);
    mutation.complete((200, '{"ok":true}', null));
    await tester.pumpAndSettle();
    expect(calls.map((call) => call.base), everyElement(vpsApiBase(_a.url)));
    expect(calls.where((call) => call.path == 'devices'), hasLength(1));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('sign-out confirmation cannot target a newly selected account', (
    tester,
  ) async {
    final calls = <_Call>[];
    final container = await _host(tester, calls: calls);
    final closed = vpsShowDevices(confirmKick: true);
    await tester.pumpAndSettle();
    final confirm = _dialogButton(tester, 'Sign out').onPressed!;
    container.read(_selected.notifier).select(_b);
    confirm();
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.body != null), isEmpty);
    expect(find.text('Sign out'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets('feedback keeps the draft and refuses a stale Send callback', (
    tester,
  ) async {
    final outbox = _Outbox();
    final container = await _host(tester, calls: [], outbox: outbox);
    final closed = vpsShowFeedback();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Example draft');
    await tester.pump();
    final send = _dialogButton(tester, 'Send').onPressed!;
    container.read(_selected.notifier).select(_b);
    send();
    await tester.pumpAndSettle();
    expect(outbox.sent, isEmpty);
    expect(outbox.replyBases, [vpsApiBase(_a.url)]);
    expect(find.text('Example draft'), findsOneWidget);
    expect(find.text('Send'), findsNothing);
    expect(find.text('Copy details'), findsOneWidget);
    expect(find.textContaining('sending is paused'), findsOneWidget);
    outbox.reply.complete([]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  for (final outcome in [
    VpsFeedbackOutcome.sent,
    VpsFeedbackOutcome.unreachable,
  ]) {
    testWidgets('newer edits survive a completed $outcome submission', (
      tester,
    ) async {
      final outbox = _Outbox()..pendingSend = Completer<VpsFeedbackAnswer>();
      await _host(tester, calls: [], outbox: outbox);
      final closed = vpsShowFeedback();
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'first draft');
      await tester.tap(find.text('Send'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'newer draft');
      outbox.pendingSend!.complete((outcome: outcome, id: 1, retryAfter: null));
      await tester.pumpAndSettle();
      expect(find.text('newer draft'), findsOneWidget);
      expect(find.textContaining('newer edits'), findsOneWidget);
      expect(outbox.sent, hasLength(1));
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await closed;
    });
  }

  testWidgets(
    'the panel limit counts Unicode code points and preserves excess text',
    (tester) async {
      final outbox = _Outbox();
      await _host(tester, calls: [], outbox: outbox);
      final closed = vpsShowFeedback();
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      final valid = '${'字' * 999}🙂';
      final tooLong = '字$valid';
      final oldSend = _dialogButton(tester, 'Send').onPressed!;
      await tester.enterText(input, tooLong);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, tooLong);
      expect(_dialogButton(tester, 'Send').onPressed, isNull);
      oldSend();
      await tester.pump();
      expect(outbox.sent, isEmpty);
      final combining = '${'字' * 999}e\u0301';
      await tester.enterText(input, combining);
      await tester.pumpAndSettle();
      expect(find.text('1001/1000'), findsOneWidget);
      expect(_dialogButton(tester, 'Send').onPressed, isNull);
      await tester.enterText(input, valid);
      await tester.pumpAndSettle();
      expect(find.text('1000/1000'), findsOneWidget);
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(outbox.notes, [valid]);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await closed;
    },
  );

  testWidgets('loading older notes can be retried without losing a draft', (
    tester,
  ) async {
    final outbox = _Outbox();
    await _host(tester, calls: [], outbox: outbox);
    final closed = vpsShowFeedback();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'keep this draft');
    outbox.reply.complete(null);
    await tester.pumpAndSettle();
    outbox.reply = Completer<List<VpsFeedbackItem>?>();
    await tester.ensureVisible(find.text('Try again'));
    await tester.tap(find.text('Try again'));
    await tester.pump();
    outbox.reply.complete([const VpsFeedbackItem(id: 2, text: 'Older note')]);
    await tester.pumpAndSettle();
    expect(outbox.replyBases, hasLength(2));
    expect(find.textContaining('Older note'), findsOneWidget);
    expect(find.text('keep this draft'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
  });

  testWidgets(
    'reply receipts follow actual scrolling and retain their version',
    (tester) async {
      final outbox = _Outbox();
      await _host(tester, calls: [], outbox: outbox);
      final closed = vpsShowFeedback();
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final at = DateTime.utc(2026);
      outbox.reply.complete([
        for (var i = 1; i <= 10; i++)
          VpsFeedbackItem(
            id: i,
            text: 'Question $i\nmore context\nmore details',
            answer: 'Reply $i',
            unread: i == 9 ? false : null,
            answeredAt: at,
          ),
      ]);
      await tester.pumpAndSettle();
      expect(outbox.receipts.containsKey(10), isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.ensureVisible(find.textContaining('Reply 10'));
      await tester.pumpAndSettle();
      expect(outbox.receipts.containsKey(10), isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(outbox.receipts[10], at);
      expect(outbox.receipts.containsKey(9), isFalse);
      expect(outbox.reads.where((id) => id == 10), hasLength(1));
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await closed;
    },
  );

  testWidgets('late feedback completion does not close the changed dialog', (
    tester,
  ) async {
    final outbox = _Outbox()..pendingSend = Completer<VpsFeedbackAnswer>();
    final container = await _host(tester, calls: [], outbox: outbox);
    final closed = vpsShowFeedback();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Keep this draft');
    await tester.pump();
    await tester.tap(find.text('Send'));
    await tester.pump();
    container.read(_selected.notifier).select(_b);
    outbox.pendingSend!.complete((
      outcome: VpsFeedbackOutcome.sent,
      id: 1,
      retryAfter: null,
    ));
    await tester.pumpAndSettle();
    expect(outbox.sent, [vpsApiBase(_a.url)]);
    expect(find.text('Keep this draft'), findsOneWidget);
    expect(find.textContaining('sending is paused'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await closed;
    outbox.reply.complete([]);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'copied feedback keeps the diagnostics captured for its account',
    (tester) async {
      final outbox = _Outbox();
      final container = await _host(tester, calls: [], outbox: outbox);
      container.read(logsProvider.notifier).add(Log.app('account A marker'));
      final closed = vpsShowFeedback();
      await tester.pumpAndSettle();
      container.read(_selected.notifier).select(_b);
      container.read(logsProvider.notifier).add(Log.app('account B marker'));
      await tester.pumpAndSettle();
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.tap(find.text('Copy details'));
      await tester.pump();
      expect(copied, contains('account A marker'));
      expect(copied, isNot(contains('account B marker')));
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await closed;
      outbox.reply.complete([]);
      await tester.pump();
    },
  );
}
