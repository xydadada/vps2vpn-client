import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/subscriptions.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/subscription_notice.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart' show Override;
import 'package:prism_ui/prism_ui.dart' show SelectableText, ThemeMode;

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _info = SubscriptionInfo(
  total: 100,
  announce: 'Account paused: renew to continue',
  webPageUrl: 'https://panel.example/me',
  supportUrl: 'tg://resolve?domain=help',
);

const _profile = Profile(
  id: 1,
  type: ProfileType.url,
  label: 'Line',
  url: 'https://panel.example/s/token',
  autoUpdateDuration: Duration(hours: 1),
  subscriptionInfo: _info,
);

Future<ProviderContainer> _pump(
  WidgetTester tester,
  Widget child, {
  List<Override> overrides = const [],
  Size size = const Size(1200, 1800),
  Locale locale = const Locale('en'),
  double scale = 1,
  ThemeMode themeMode = ThemeMode.system,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final container = ProviderContainer(overrides: overrides);
  addTearDown(container.dispose);
  globalState.container = container;
  container.read(viewSizeProvider.notifier).update((_) => size);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(locale: locale, themeMode: themeMode, child: child),
    ),
  );
  await tester.pump();
  return container;
}

void main() {
  for (final zh in [false, true]) {
    for (final scale in [1.0, 2.0]) {
      for (final dark in [false, true]) {
        testWidgets('full notice is readable at narrow width '
            'zh=$zh scale=$scale dark=$dark', (tester) async {
          final announcement = zh
              ? '${'维护前请保存当前设置。' * 16} END-42'
              : '${'Save settings. ' * 12} END-42';
          expect(announcement.runes.length, lessThanOrEqualTo(200));
          await _pump(
            tester,
            HostScaffold(
              body: VpsSubscriptionExtras(
                info: _info.copyWith(announce: announcement),
              ),
            ),
            size: const Size(320, 900),
            locale: Locale(zh ? 'zh' : 'en'),
            scale: scale,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          );
          final preview = find.byKey(
            const ValueKey('subscription-announcement-preview'),
          );
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: preview, matching: find.byType(RichText)),
          );
          expect(paragraph.didExceedMaxLines, isTrue);
          final full = find.text(zh ? '全文' : 'Read full notice');
          expect(full, findsOneWidget);
          await tester.tap(full);
          await tester.pumpAndSettle();
          final selected = tester.widget<SelectableText>(
            find.byType(SelectableText),
          );
          expect(selected.textSpan?.toPlainText(), announcement);
          expect(selected.maxLines, isNull);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(zh ? '关闭' : 'Close'));
          await tester.pumpAndSettle();
          expect(find.byType(SelectableText), findsNothing);
          expect(full, findsOneWidget);
        });
      }
    }
  }

  testWidgets('a keyboard can open and dismiss the full notice', (
    tester,
  ) async {
    final announcement = '${'Save settings. ' * 12} END-42';
    await _pump(
      tester,
      HostScaffold(
        body: VpsSubscriptionExtras(
          info: SubscriptionInfo(announce: announcement),
        ),
      ),
      size: const Size(320, 900),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the extras show the announcement and both links', (
    tester,
  ) async {
    await _pump(
      tester,
      const HostScaffold(body: VpsSubscriptionExtras(info: _info)),
    );

    expect(find.text('Account paused: renew to continue'), findsOneWidget);
    expect(find.text('My page'), findsOneWidget);
    expect(find.text('Contact support'), findsOneWidget);
    expect(find.text('Read full notice'), findsNothing);
  });

  testWidgets('a link asks before it leaves the app', (tester) async {
    await _pump(
      tester,
      const HostScaffold(body: VpsSubscriptionExtras(info: _info)),
    );

    await tester.tap(find.text('Contact support'));
    await tester.pumpAndSettle();

    expect(find.text('External link'), findsOneWidget);
    expect(find.text('tg://resolve?domain=help'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('External link'), findsNothing);
  });

  testWidgets('a subscription without extras shows nothing', (tester) async {
    await _pump(
      tester,
      const HostScaffold(
        body: VpsSubscriptionExtras(info: SubscriptionInfo(total: 100)),
      ),
    );

    expect(hasSubscriptionExtras(const SubscriptionInfo(total: 1)), isFalse);
    expect(hasSubscriptionExtras(null), isFalse);
    expect(find.byType(Wrap), findsNothing);
    expect(find.text('My page'), findsNothing);
  });

  testWidgets('the overview notice follows the announcement in use', (
    tester,
  ) async {
    await _pump(
      tester,
      const HostScaffold(body: VpsSubscriptionNotice()),
      overrides: [currentProfileProvider.overrideWithValue(_profile)],
    );
    expect(find.text('Account paused: renew to continue'), findsOneWidget);
  });

  testWidgets('the overview notice hides links without an announcement', (
    tester,
  ) async {
    await _pump(
      tester,
      const HostScaffold(body: VpsSubscriptionNotice()),
      overrides: [
        currentProfileProvider.overrideWithValue(
          _profile.copyWith(subscriptionInfo: _info.copyWith(announce: null)),
        ),
      ],
    );
    expect(find.text('My page'), findsNothing);
  });

  testWidgets('the Me page card shows the extras of a subscription', (
    tester,
  ) async {
    await _pump(
      tester,
      const VpsSubscriptionsPage(),
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([_profile])),
        vpsMemberProvider.overrideWith((ref) async => null),
        localIpProvider.overrideWithValue(null),
      ],
    );

    expect(find.text('Account paused: renew to continue'), findsOneWidget);
    expect(find.text('My page'), findsOneWidget);
    expect(find.text('Contact support'), findsOneWidget);
  });

  for (final settings in [false, true]) {
    testWidgets('the full announcement opens from '
        '${settings ? 'Settings' : 'Home'} at large text size', (tester) async {
      final announcement = '${'Save settings. ' * 12} END-42';
      final profile = _profile.copyWith(
        subscriptionInfo: _info.copyWith(announce: announcement),
      );
      await _pump(
        tester,
        settings
            ? const VpsSubscriptionsPage()
            : const HostScaffold(body: VpsSubscriptionNotice()),
        size: const Size(380, 1000),
        scale: 2,
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileProvider.overrideWithValue(profile),
          vpsMemberProvider.overrideWith((ref) async => null),
          localIpProvider.overrideWithValue(null),
        ],
      );
      final full = find.text('Read full notice');
      await tester.ensureVisible(full);
      await tester.tap(full);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SelectableText>(find.byType(SelectableText))
            .textSpan
            ?.toPlainText(),
        announcement,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
