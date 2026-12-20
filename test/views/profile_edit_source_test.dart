import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/profiles/edit.dart';
import 'package:fl_clash/widgets/widgets.dart' show DecorationListItem;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _NoopSetup extends SetupAction {
  @override
  void autoApplyProfile() {}
}

class _Actions extends ProfilesAction {
  final changes = <Profile>[];

  @override
  Future<bool> changeProfileSource(
    Profile profile, {
    bool showLoading = false,
  }) async {
    changes.add(profile);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final original = Profile.normal(
    label: 'Sub',
    url: 'https://sub.example.invalid/old',
  );
  final moved = original.copyWith(
    url: 'https://sub.example.invalid/new',
    ageSecretKey: 'new key',
    autoUpdate: false,
    autoUpdateDuration: const Duration(hours: 3),
    selectedMap: {'Main': 'Manual'},
  );
  late ProviderContainer container;
  late _Actions actions;

  Future<void> open(WidgetTester tester) async {
    final directory = Directory.systemTemp.createTempSync('profile_edit');
    addTearDown(() => directory.deleteSync(recursive: true));
    await tester.runAsync(() => useAppPaths(directory));
    actions = _Actions();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([original])),
        currentProfileIdProvider.overrideWithBuild((_, _) => original.id),
        profilesActionProvider.overrideWith(() => actions),
        setupActionProvider.overrideWith(_NoopSetup.new),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(() async => tester.pumpWidget(const SizedBox()));
    globalState.container = container;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('en'), child: SizedBox()),
      ),
    );
    unawaited(
      globalState.navigatorKey.currentState!.push<void>(
        PageRouteBuilder(
          pageBuilder: (_, _, _) => EditProfileView(profile: original),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.byTooltip(currentAppLocalizations.save));
    await tester.pumpAndSettle();
  }

  testWidgets('opening a missing subscription leaves its file absent', (
    tester,
  ) async {
    await open(tester);
    final item = find.widgetWithText(
      DecorationListItem,
      currentAppLocalizations.profile,
    );
    for (var i = 0; i < 20 && item.evaluate().isEmpty; i++) {
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();
    }
    expect(item, findsOneWidget);
    expect(
      find.text(currentAppLocalizations.profileNotDownloaded),
      findsOneWidget,
    );
    expect(find.text(0.traffic.show), findsNothing);
    expect(
      await tester.runAsync(() async => (await original.fileForRead).exists()),
      isFalse,
    );
    expect(await tester.runAsync(() => original.waitsForFirstDownload), isTrue);
  });

  testWidgets('a rename keeps the source and settings adopted while editing', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(FormRowTextField).first, 'Renamed');
    container.read(profilesProvider.notifier).put(moved);
    await save(tester);
    expect(actions.changes, isEmpty);
    expect(
      container.read(profilesProvider).single,
      moved.copyWith(label: 'Renamed'),
    );
    expect(find.byType(EditProfileView), findsNothing);
  });

  testWidgets('saving after deletion cannot recreate the subscription', (
    tester,
  ) async {
    await open(tester);
    await container.read(profilesProvider.notifier).del(original.id);
    await save(tester);
    expect(container.read(profilesProvider), isEmpty);
    expect(actions.changes, isEmpty);
    expect(
      find.text(currentAppLocalizations.profileEditConflict),
      findsOneWidget,
    );
  });

  for (final conflict in [false, true]) {
    testWidgets('explicit source change, concurrent replacement: $conflict', (
      tester,
    ) async {
      await open(tester);
      const url = 'https://sub.example.invalid/candidate';
      await tester.enterText(find.byType(FormRowTextField).at(1), url);
      if (conflict) container.read(profilesProvider.notifier).put(moved);
      await save(tester);
      if (conflict) {
        expect(actions.changes, isEmpty);
        expect(container.read(profilesProvider).single, moved);
        expect(
          find.text(currentAppLocalizations.profileEditConflict),
          findsOneWidget,
        );
      } else {
        expect(actions.changes.single, original.copyWith(url: url));
        expect(find.byType(EditProfileView), findsNothing);
      }
    });
  }
}
