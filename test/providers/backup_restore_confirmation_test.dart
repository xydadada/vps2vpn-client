import 'dart:io';

import 'package:drift/native.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/restore_journal.dart';
import 'package:fl_clash/database/database.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/app_paths.dart';
import '../helpers/preferences.dart';

Profile _profile(int id, String label) =>
    Profile(id: id, label: label, autoUpdateDuration: Duration.zero);

class _RestoreSetup extends SetupAction {
  bool running = false;
  bool stopAccepted = true;
  bool stopSuperseded = false;
  Error? stopError;
  bool applyAccepted = true;
  Error? applyError;
  int applies = 0;
  final requests = <bool>[];

  @override
  void build() {}

  @override
  bool get wantsRunning => running;

  @override
  Future<bool> setRunning(bool value, {bool initialize = false}) async {
    requests.add(value);
    if (stopError case final error?) throw error;
    if (!stopAccepted) return false;
    running = stopSuperseded || value;
    return true;
  }

  @override
  Future<bool> fullSetup() async {
    applies++;
    if (applyError case final error?) throw error;
    return applyAccepted;
  }
}

class _FailingRestoreDatabase extends Database {
  _FailingRestoreDatabase(this.beforeFailure) : super(NativeDatabase.memory());

  final Future<void> Function() beforeFailure;

  @override
  Future<void> restore(
    List<Profile> profiles,
    List<Script> scripts,
    List<Rule> rules,
    List<DisabledRule> disabledRules,
    List<ProxyGroup> proxyGroups, {
    List<ClashProvider> clashProviders = const [],
    List<CustomProxy> customProxies = const [],
    List<ProxyDialer> proxyDialers = const [],
    List<MitmModule> mitmModules = const [],
    bool isOverride = false,
    bool allowEmptyOverride = false,
    String? commitMark,
  }) async {
    await beforeFailure();
    throw StateError('synthetic restore refusal');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database store;
  late Directory home;
  late _RestoreSetup setup;
  late ProviderContainer container;

  setUp(() async {
    await mockPreferences({'version': 1});
    loadAppLocalizations(const Locale('en'));
    home = await Directory.systemTemp.createTemp('backup-confirmation-');
    await useAppPaths(home);
    store = Database(NativeDatabase.memory());
    database = store;
    setup = _RestoreSetup();
    container = ProviderContainer(
      overrides: [setupActionProvider.overrideWith(() => setup)],
    )..listen(configProvider, (_, _) {});
  });

  tearDown(() async {
    container.dispose();
    await store.close();
    await home.delete(recursive: true);
  });

  BackupAction action() => container.read(backupActionProvider.notifier);

  Future<File> profileFile(int id, String contents) async {
    final file = File(await appPath.getProfilePath('$id'));
    await file.parent.create(recursive: true);
    await file.writeAsString(contents);
    return file;
  }

  Future<String> archive() async {
    final path = join(home.path, 'saved.zip');
    expect(
      await action().backup((source) async {
        await File(source).copy(path);
        return true;
      }),
      isTrue,
    );
    return path;
  }

  void overrideRestore() {
    container
        .read(appSettingProvider.notifier)
        .update(
          (state) => state.copyWith(restoreStrategy: RestoreStrategy.override),
        );
  }

  Future<List<Directory>> recoveryDirs() async => [
    await for (final entry in Directory(await appPath.tempPath).list())
      if (entry is Directory && basename(entry.path).startsWith('backup'))
        entry,
  ];

  for (final refusal in ['false', 'exception', 'superseded']) {
    test(
      'a $refusal stop leaves live files, rows and selection intact',
      () async {
        await store.profilesDao.putAll([_profile(7, 'Backup').toCompanion()]);
        final restoredFile = await profileFile(7, 'from backup');
        final path = await archive();
        await store.delete(store.profiles).go();
        await restoredFile.delete();
        await store.profilesDao.putAll([_profile(42, 'Current').toCompanion()]);
        final current = await profileFile(42, 'current');
        container.read(currentProfileIdProvider.notifier).value = 42;
        overrideRestore();
        setup.running = true;
        setup.stopAccepted = refusal != 'false';
        setup.stopSuperseded = refusal == 'superseded';
        if (refusal == 'exception') {
          setup.stopError = StateError('synthetic stop');
        }

        await expectLater(
          action().restore(RestoreOption.onlyProfiles, (_) async => path),
          throwsA(
            refusal == 'exception'
                ? isA<StateError>()
                : isA<MessageException>(),
          ),
        );

        expect(await store.profilesDao.ids().get(), [42]);
        expect(await current.readAsString(), 'current');
        expect(await restoredFile.exists(), isFalse);
        expect(container.read(currentProfileIdProvider), 42);
        expect(setup.applies, 0);
        expect(await recoveryDirs(), isEmpty);
      },
    );
  }

  for (final strategy in RestoreStrategy.values) {
    test('an empty snapshot follows ${strategy.name} semantics', () async {
      final path = await archive();
      await store.profilesDao.putAll([_profile(42, 'Current').toCompanion()]);
      container.read(currentProfileIdProvider.notifier).value = 42;
      container
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(restoreStrategy: strategy));
      setup.running = true;

      expect(
        await action().restore(RestoreOption.onlyProfiles, (_) async => path),
        isTrue,
      );

      final overrides = strategy == RestoreStrategy.override;
      expect(await store.profilesDao.ids().get(), overrides ? isEmpty : [42]);
      expect(container.read(currentProfileIdProvider), overrides ? null : 42);
      expect(setup.requests, [false]);
      expect(setup.running, isFalse);
      expect(setup.applies, 1);
    });
  }

  test('settings without a database do not clear an override target', () async {
    await store.profilesDao.putAll([_profile(42, 'Current').toCompanion()]);
    container.read(currentProfileIdProvider.notifier).value = 42;
    overrideRestore();

    await action().applyRestore(
      const MigrationData(),
      RestoreOption.onlyProfiles,
    );

    expect(await store.profilesDao.ids().get(), [42]);
    expect(container.read(currentProfileIdProvider), 42);
  });

  for (final rejected in ['false', 'exception']) {
    test('an apply $rejected cannot report complete restore success', () async {
      await store.profilesDao.putAll([_profile(7, 'Backup').toCompanion()]);
      await profileFile(7, 'new contents');
      final path = await archive();
      await store.profilesDao.setAll([_profile(42, 'Current')]);
      container.read(currentProfileIdProvider.notifier).value = 42;
      overrideRestore();
      setup.running = true;
      setup.applyAccepted = rejected != 'false';
      if (rejected == 'exception') {
        setup.applyError = StateError('synthetic apply');
      }

      await expectLater(
        action().restore(RestoreOption.onlyProfiles, (_) async => path),
        throwsA(
          rejected == 'exception' ? isA<StateError>() : isA<MessageException>(),
        ),
      );

      expect(await store.profilesDao.ids().get(), [7]);
      expect(container.read(currentProfileIdProvider), 7);
      expect(setup.running, isFalse);
      expect(setup.requests, [false]);
      setup.applyAccepted = true;
      setup.applyError = null;
      expect(
        await action().restore(RestoreOption.onlyProfiles, (_) async => path),
        isTrue,
      );
      expect(setup.applies, 2);
    });
  }

  test('restoring the same id applies its replaced file and new row', () async {
    await store.profilesDao.putAll([_profile(42, 'Backup').toCompanion()]);
    final file = await profileFile(42, 'new contents');
    final path = await archive();
    await store.profilesDao.putAll([_profile(42, 'Current').toCompanion()]);
    await file.writeAsString('current contents');
    container.read(currentProfileIdProvider.notifier).value = 42;
    setup.running = true;

    expect(
      await action().restore(RestoreOption.onlyProfiles, (_) async => path),
      isTrue,
    );

    expect(await file.readAsString(), 'new contents');
    expect(container.read(profilesProvider).single.label, 'Backup');
    expect(container.read(currentProfileIdProvider), 42);
    expect(setup.applies, 1);
    expect(setup.requests, [false]);
  });

  test(
    'a failed compensation keeps recovery files and restores other entries',
    () async {
      await store.profilesDao.putAll([
        _profile(41, 'Backup one').toCompanion(),
        _profile(42, 'Backup two').toCompanion(),
      ]);
      final first = await profileFile(41, 'new first');
      final second = await profileFile(42, 'new second');
      final path = await archive();
      await first.writeAsString('old first');
      await second.writeAsString('old second');
      await store.close();
      store = _FailingRestoreDatabase(() async {
        await first.delete();
        await Directory(first.path).create();
      });
      database = store;
      await store.profilesDao.putAll([
        _profile(41, 'Current one').toCompanion(),
        _profile(42, 'Current two').toCompanion(),
      ]);

      await expectLater(
        action().restore(RestoreOption.onlyProfiles, (_) async => path),
        throwsA(
          isA<MessageException>().having(
            (error) => error.message,
            'recovery location',
            contains('Recovery files were kept'),
          ),
        ),
      );

      // The old copy stays in the data directory's restore journal, which the
      // next start tries again (#228).
      final kept = Directory(
        join(await appPath.homeDirPath, restoreJournalDirName),
      );
      final original = File(join(kept.path, 'old', 'profiles', '41.yaml'));
      expect(await original.readAsString(), 'old first');
      expect(await second.readAsString(), 'old second');
      expect(
        (await store.profilesDao.query().get()).first.label,
        'Current one',
      );
      expect(setup.applies, 0);

      // The directory in the way is gone by the next start: the old file
      // comes back then, and the journal goes.
      await Directory(first.path).delete();
      expect(await recoverInterruptedRestore(), RestoreRecovery.rolledBack);
      expect(await first.readAsString(), 'old first');
      expect(await kept.exists(), isFalse);
    },
  );
}
