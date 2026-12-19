import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/feedback.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:prism_ui/prism_ui.dart' show TextField;

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _a = Profile(
  id: 1,
  type: ProfileType.url,
  url: 'https://example.com/s/AAAAAAAAAAAAAAAA',
  autoUpdateDuration: Duration.zero,
);
final _b = _a.copyWith(id: 2, url: 'https://example.com/s/BBBBBBBBBBBBBBBB');
const _enabled = VpsMemberResult(
  member: VpsMember(name: 'A', enabled: true, feedback: true),
);

VpsFeedbackDraft _note(Profile profile, {bool refused = false}) =>
    VpsFeedbackDraft(
      base: vpsApiBase(profile.url)!.toString(),
      at: DateTime.utc(2026),
      body: {'text': 'Note for ${profile.id}'},
      refused: refused,
    );

Future<ProviderContainer> _show(
  WidgetTester tester, {
  List<VpsFeedbackDraft> drafts = const [],
  FutureOr<VpsMemberResult?> Function(Profile?)? member,
}) async {
  final load = vpsFeedbackLoad;
  addTearDown(() => vpsFeedbackLoad = load);
  vpsFeedbackLoad = () async =>
      jsonEncode([for (final draft in drafts) draft.toJson()]);
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles([_a, _b])),
      currentProfileIdProvider.overrideWithBuild((_, _) => _a.id),
      currentGroupsStateProvider.overrideWithValue(
        const GroupsState(value: []),
      ),
      isStartProvider.overrideWithValue(false),
      vpsMemberProvider.overrideWith((ref) async {
        final profile = ref.watch(currentProfileProvider);
        return member == null ? _enabled : member(profile);
      }),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  globalState.packageInfo = PackageInfo(
    appName: 'vps2vpn',
    packageName: 'example.client',
    version: '1.0.40',
    buildNumber: '1',
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const TestApp(locale: Locale('en'), child: VpsFeedbackRow()),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('copy only when the server does not accept feedback', (
    tester,
  ) async {
    await _show(
      tester,
      member: (_) => const VpsMemberResult(
        member: VpsMember(name: 'A', enabled: true, feedback: false),
      ),
    );
    expect(find.text('Copy masked diagnostic details'), findsOneWidget);
    expect(find.textContaining('Send the problem'), findsNothing);
  });

  testWidgets(
    'cold start and switching separate refused and queued notes by token',
    (tester) async {
      final container = await _show(
        tester,
        drafts: [_note(_a), _note(_a, refused: true), _note(_b), _note(_b)],
      );
      expect(find.text('1 failed · 1 queued'), findsOneWidget);
      container.read(currentProfileIdProvider.notifier).value = _b.id;
      await tester.pumpAndSettle();
      expect(find.text('2 queued'), findsOneWidget);
      expect(find.textContaining('failed'), findsNothing);
    },
  );

  testWidgets('a refused note can be recovered when sending is unavailable', (
    tester,
  ) async {
    await _show(
      tester,
      drafts: [_note(_b, refused: true), _note(_a, refused: true)],
      member: (_) => null,
    );
    expect(find.text('1 failed · View draft'), findsOneWidget);
    await tester.tap(find.text('Feedback'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Note for 1',
    );
    expect(find.text('Copy details'), findsOneWidget);
    expect(find.text('Preview what will be copied'), findsOneWidget);
    expect(find.text('Send'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('no subscription offers copying without claiming a switch', (
    tester,
  ) async {
    final container = await _show(tester, drafts: [_note(_a, refused: true)]);
    container.read(currentProfileIdProvider.notifier).value = null;
    await tester.pumpAndSettle();
    expect(find.text('Copy masked diagnostic details'), findsOneWidget);
    await tester.tap(find.text('Feedback'));
    await tester.pumpAndSettle();
    expect(find.textContaining('The subscription changed'), findsNothing);
    expect(
      find.textContaining('Direct feedback is unavailable'),
      findsOneWidget,
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('switching suspends sending until the new account responds', (
    tester,
  ) async {
    final next = Completer<VpsMemberResult?>();
    final container = await _show(
      tester,
      member: (p) => p?.id == _a.id ? _enabled : next.future,
    );
    expect(find.textContaining('Send the problem'), findsOneWidget);
    container.read(currentProfileIdProvider.notifier).value = _b.id;
    await tester.pumpAndSettle();
    expect(find.text('Copy masked diagnostic details'), findsOneWidget);
    next.complete(
      const VpsMemberResult(
        member: VpsMember(
          name: 'B',
          enabled: true,
          feedback: true,
          feedbackUnread: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('The admin answered you'), findsOneWidget);
  });
}
