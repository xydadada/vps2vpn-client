import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _FileImport extends ProfilesAction {
  _FileImport(this.done, {required this.adds});

  final Completer<void> done;
  final bool adds;
  var calls = 0;

  @override
  Future<void> addProfileFormFile() async {
    calls++;
    await done.future;
    if (adds) {
      ref
          .read(profilesProvider.notifier)
          .put(
            const Profile(
              id: 7,
              label: 'local.yaml',
              autoUpdateDuration: Duration(hours: 1),
            ),
          );
    }
  }
}

Future<(_FileImport, List<int>)> _pump(
  WidgetTester tester, {
  required bool adds,
}) async {
  final action = _FileImport(Completer<void>(), adds: adds);
  final added = <int>[];
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(TestProfiles.new),
      profilesActionProvider.overrideWith(() => action),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        includeNavigatorKey: false,
        locale: const Locale('en'),
        child: VpsImportField(withFile: true, onAdded: () => added.add(1)),
      ),
    ),
  );
  await tester.pump();
  return (action, added);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.rebind();
  });

  testWidgets('phone import has aligned actions and paste waits for consent', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const link = 'https://example.com/subscription/test';
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': link};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final (action, added) = await _pump(tester, adds: true);
    Rect button(String text) =>
        tester.getRect(find.widgetWithText(VpsButton, text));
    final primary = button('Import');
    expect(primary.width, tester.getSize(find.byType(VpsField)).width);
    expect(primary.center.dx, tester.getCenter(find.text('Import')).dx);
    final paste = button('Paste');
    final file = button('File');
    expect(paste.width, file.width);
    expect(paste.top, file.top);
    expect(paste.left, primary.left);
    expect(file.right, primary.right);
    for (final target in [primary, paste, file]) {
      expect(target.height, greaterThanOrEqualTo(48));
    }
    await tester.tapAt(paste.topLeft + const Offset(6, 6));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      link,
    );
    expect(action.calls, 0);
    expect(added, isEmpty);
    await tester.tap(find.text('File'));
    await tester.pump();
    expect(action.calls, 1);
    expect(find.text('Importing…'), findsOneWidget);
    action.done.complete();
    await tester.pumpAndSettle();
    expect(added, [1]);
  });

  testWidgets('a local file import holds the buttons and moves on once added', (
    tester,
  ) async {
    final (action, added) = await _pump(tester, adds: true);

    await tester.tap(find.text('Local file'));
    await tester.pump();
    expect(find.text('Importing…'), findsOneWidget);
    await tester.tap(find.text('Local file'));
    await tester.pump();
    expect(action.calls, 1);

    action.done.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Import'), findsOneWidget);
    expect(added, [1]);
  });

  testWidgets('a cancelled file pick neither moves on nor stays busy', (
    tester,
  ) async {
    final (action, added) = await _pump(tester, adds: false);

    await tester.tap(find.text('Local file'));
    await tester.pump();
    action.done.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Import'), findsOneWidget);
    expect(added, isEmpty);
  });
}
