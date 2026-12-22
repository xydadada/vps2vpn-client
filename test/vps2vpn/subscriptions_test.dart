import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/mine.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:fl_clash/vps2vpn/subscriptions.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _gb = 1024 * 1024 * 1024;

Profile _profile(int id, String label, {int usedGb = 0, String? url}) =>
    Profile(
      id: id,
      type: ProfileType.url,
      label: label,
      url: url ?? 'https://sub$id.example/link',
      autoUpdateDuration: const Duration(hours: 1),
      subscriptionInfo: SubscriptionInfo(
        download: usedGb * _gb,
        total: 100 * _gb,
      ),
    );

class _Actions extends ProfilesAction {
  final deleted = <int>[];
  final imports = <({String link, bool use})>[];

  @override
  void build() {}

  @override
  Future<List<Profile>> providerUsers(Profile profile) async => const [];

  @override
  Future<void> deleteProfile(int id) async => deleted.add(id);

  @override
  Future<Profile?> importProfileFromLink(
    String link, {
    String? label,
    String ageSecretKey = '',
    bool use = false,
  }) async {
    imports.add((link: link, use: use));
    final profile = _profile(9, 'New', url: link);
    putProfile(profile, select: use);
    return profile;
  }
}

Future<(ProviderContainer, _Actions)> _pump(
  WidgetTester tester,
  Widget child, {
  required List<Profile> profiles,
  int? current,
  VpsMemberResult? member,
}) async {
  final actions = _Actions();
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles(profiles)),
      profilesActionProvider.overrideWith(() => actions),
      currentProfileIdProvider.overrideWithBuild((_, _) => current),
      vpsMemberProvider.overrideWith((ref) async => member),
      localIpProvider.overrideWithValue(null),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  container.listen(currentProfileIdProvider, (_, _) {});
  tester.view.physicalSize = const Size(1000, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  vpsTab.value = vpsTabSubs;
  addTearDown(() => vpsTab.value = vpsTabHome);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(locale: const Locale('en'), child: child),
    ),
  );
  await tester.pumpAndSettle();
  return (container, actions);
}

Finder _in(String label, Finder matching) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(VpsCard)),
  matching: matching,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final two = [
    _profile(1, 'Home', usedGb: 40),
    _profile(2, 'Work', usedGb: 70),
  ];

  testWidgets('each card names its subscription, state, traffic and actions', (
    tester,
  ) async {
    final (container, _) = await _pump(
      tester,
      const VpsSubscriptionsPage(),
      profiles: two,
      current: 2,
    );
    // The one in use comes first, whatever the order of the list.
    expect(
      tester.getTopLeft(find.text('Work')).dy,
      lessThan(tester.getTopLeft(find.text('Home')).dy),
    );
    expect(_in('Work', find.text('In use')), findsOneWidget);
    expect(_in('Work', find.text('Use this one')), findsNothing);
    expect(_in('Work', find.text('Used 70 GB of 100 GB')), findsOneWidget);
    expect(_in('Home', find.text('In use')), findsNothing);
    expect(_in('Home', find.text('From sub1.example')), findsOneWidget);
    expect(_in('Home', find.text('Used 40 GB of 100 GB')), findsOneWidget);
    for (final label in ['Update', 'Rename', 'Delete']) {
      expect(_in('Home', find.text(label)), findsOneWidget);
    }
    await tester.tap(_in('Home', find.text('Use this one')));
    await tester.pumpAndSettle();
    expect(container.read(currentProfileIdProvider), 1);
    expect(_in('Home', find.text('In use')), findsOneWidget);
  });

  testWidgets('the account in use shows on its own card, once', (tester) async {
    await _pump(
      tester,
      const VpsSubscriptionsPage(),
      profiles: [
        _profile(1, 'Home', usedGb: 40, url: 'https://a.example/s/${'a' * 20}'),
        two[1],
      ],
      current: 1,
      member: const VpsMemberResult(
        member: VpsMember(
          name: 'Ann',
          enabled: true,
          usedDown: 41 * _gb,
          quotaGb: 100,
          unlimited: false,
        ),
      ),
    );
    expect(_in('Home', find.text('Account: Ann')), findsOneWidget);
    expect(_in('Home', find.text('Used 41 GB of 100 GB')), findsOneWidget);
    expect(find.text('Used 40 GB of 100 GB'), findsNothing);
    expect(_in('Home', find.byType(VpsBar)), findsOneWidget);
    expect(_in('Home', find.text('Open member center')), findsOneWidget);
    expect(_in('Work', find.text('Open member center')), findsNothing);
  });

  testWidgets('deleting asks first and says what is used next', (tester) async {
    final (_, actions) = await _pump(
      tester,
      const VpsSubscriptionsPage(),
      profiles: two,
      current: 1,
    );
    await tester.tap(_in('Home', find.text('Delete')));
    await tester.pumpAndSettle();
    expect(find.textContaining('"Work" is used instead'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(actions.deleted, isEmpty);
    await tester.tap(_in('Work', find.text('Delete')));
    await tester.pumpAndSettle();
    expect(find.textContaining('not affected'), findsOneWidget);
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(actions.deleted, [2]);
  });

  for (final use in [false, true]) {
    testWidgets('an import ${use ? 'asked to be used' : 'by itself'} '
        '${use ? 'switches' : 'leaves the one in use'}', (tester) async {
      final (container, actions) = await _pump(
        tester,
        const VpsSubscriptionsPage(),
        profiles: two,
        current: 1,
      );
      expect(find.text('Imports only; "Home" stays in use'), findsOneWidget);
      if (use) {
        await tester.tap(find.text('Use it right away'));
        await tester.pumpAndSettle();
      }
      const link = 'https://new.example/sub';
      await tester.enterText(find.byType(EditableText), link);
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
      expect(actions.imports, [(link: link, use: use)]);
      expect(container.read(currentProfileIdProvider), use ? 9 : 1);
      expect(vpsTab.value, use ? vpsTabHome : vpsTabSubs);
      expect(
        _in('New', find.text('In use')),
        use ? findsOneWidget : findsNothing,
      );
    });

    testWidgets('the clipboard offer can import with use: $use', (
      tester,
    ) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? {'text': 'https://copied-$use.example/subscription/x'}
            : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final (container, _) = await _pump(
        tester,
        const VpsClipboardOffer(),
        profiles: two,
        current: 1,
      );
      await tester.tap(find.text(use ? 'Import and use' : 'Import only'));
      await tester.pumpAndSettle();
      expect(container.read(profilesProvider), hasLength(3));
      expect(container.read(currentProfileIdProvider), use ? 9 : 1);
    });
  }

  testWidgets('the first import is used at once, without a question', (
    tester,
  ) async {
    final (container, _) = await _pump(
      tester,
      const VpsSubscriptionsPage(),
      profiles: [],
    );
    expect(find.text('Use it right away'), findsNothing);
    await tester.enterText(
      find.byType(EditableText),
      'https://new.example/sub',
    );
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();
    expect(container.read(currentProfileIdProvider), 9);
    expect(vpsTab.value, vpsTabHome);
  });

  testWidgets('Settings leads to the page, and back leaves it', (tester) async {
    await _pump(tester, const VpsShell(), profiles: two, current: 1);
    expect(find.byType(VpsSubscriptionsPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(VpsMePage), findsOneWidget);
    expect(
      find.text('Using "Home" · Used 40 GB of 100 GB · 2 in all'),
      findsOneWidget,
    );
    await tester.tap(find.text('Subscriptions'));
    await tester.pumpAndSettle();
    expect(vpsTab.value, vpsTabSubs);
    await tester.tap(find.bySemanticsLabel('Back to Settings'));
    expect(vpsTab.value, vpsTabMe);
  });
}
