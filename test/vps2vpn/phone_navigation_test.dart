import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

Future<void> _openSettings(
  WidgetTester tester,
  Size size, {
  int tab = vpsTabMe,
}) async {
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles([])),
      vpsMemberProvider.overrideWith((ref) async => null),
      localIpProvider.overrideWithValue(null),
    ],
  );
  globalState.container = container;
  addTearDown(container.dispose);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 1.5;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  vpsTab.value = tab;
  addTearDown(() => vpsTab.value = vpsTabHome);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const TestApp(locale: Locale('en'), child: VpsShell()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Use the shipped letter widths for the five labels on a narrow phone.
    final font = FontLoader('Inter');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Inter-$weight.ttf'));
    }
    await font.load();
  });

  testWidgets('large labels leave the whole tab tappable above system bars', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(bottom: 24);
    await _openSettings(tester, const Size(280, 780));
    final home = tester.widget<Text>(find.text('Home'));
    expect(home.semanticsLabel, 'Overview');
    final nodes = find.ancestor(
      of: find.text('Nodes'),
      matching: find.byType(VpsPressable),
    );
    final bounds = tester.getRect(nodes);
    expect(bounds.width, greaterThanOrEqualTo(48));
    expect(bounds.height, greaterThanOrEqualTo(48));
    expect(bounds.bottom, lessThan(780 - 24));
    await tester.tapAt(bounds.topLeft + const Offset(4, 4));
    expect(vpsTab.value, vpsTabServers);
  });

  testWidgets('content and system insets leave an exclusive area for tabs', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    await _openSettings(tester, const Size(320, 640));
    final page = find.byType(VpsPage);
    final nav = find.ancestor(
      of: find.text('Nodes'),
      matching: find.byType(VpsPressable),
    );
    expect(tester.getBottomLeft(page).dy, lessThan(tester.getTopLeft(nav).dy));
    expect(tester.getBottomLeft(nav).dy, lessThanOrEqualTo(640 - 24));
    await tester.tap(nav);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(page, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('large text gives page actions the available width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    globalState.container = container;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          locale: Locale('en'),
          child: VpsPage(
            title: 'Nodes',
            subtitle: 'Click to switch',
            action: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                VpsButton(
                  label: 'Testing AI…',
                  icon: VpsIcon.sparkle,
                  onTap: null,
                ),
                VpsButton(label: 'Testing…', icon: VpsIcon.bolt, onTap: null),
              ],
            ),
            children: [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Testing AI…')).dy,
      greaterThan(tester.getBottomLeft(find.text('Click to switch')).dy),
    );
    expect(tester.getBottomRight(find.text('Testing…')).dx, lessThan(320));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the keyboard leaves the import editor visible and focused', (
    tester,
  ) async {
    await _openSettings(tester, const Size(320, 780), tab: vpsTabSubs);
    final field = find.byType(EditableText).first;
    await tester.enterText(field, 'example');
    final page = tester.state(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 500);
    await tester.pumpAndSettle();
    expect(find.text('Nodes'), findsNothing);
    expect(tester.getBottomRight(field).dy, lessThanOrEqualTo(280));
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    expect(tester.state(field), same(page));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.text('Nodes'), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, 'example');
  });

  testWidgets('the last tab remains reachable on a short landscape screen', (
    tester,
  ) async {
    await _openSettings(tester, const Size(900, 320));
    final settings = find.text('Settings').first;
    await tester.ensureVisible(settings);
    await tester.pumpAndSettle();
    expect(settings.hitTestable(), findsOneWidget);
  });
}
