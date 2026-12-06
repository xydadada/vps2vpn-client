import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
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
