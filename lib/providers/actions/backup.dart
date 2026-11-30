part of '../action.dart';

typedef BackupDelivery = Future<bool> Function(String archivePath);

/// Returns the archive to restore, or null when the user backed out. A source
/// that downloads writes to [downloadPath], which is removed afterwards.
typedef BackupFetch = Future<String?> Function(String downloadPath);

class _RestoreRollbackFailure implements Exception {
  const _RestoreRollbackFailure(this.directory);

  final String directory;
}

/// Finishes a restore the process did not live to finish: the rows decide,
/// through the mark committed with them, whether the old files go back or the
/// new ones stay. Runs at start, before the profiles are read.
Future<RestoreRecovery> recoverInterruptedRestore() async {
  final journal = RestoreJournal(await appPath.homeDirPath);
  final result = await journal.recover(
    committed: database.hasRestoreMark,
    forget: database.forgetRestoreMark,
  );
  if (result != RestoreRecovery.none) {
    commonPrint.log(
      'interrupted restore: ${result.name}',
      logLevel: result == RestoreRecovery.failed
          ? LogLevel.warning
          : LogLevel.info,
    );
  }
  return result;
}

@Riverpod(keepAlive: true)
class BackupAction extends _$BackupAction {
  @override
  void build() {}

  Future<bool> backup(BackupDelivery deliver) {
    return _withWorkDir((workDir) async {
      final String archivePath;
      try {
        archivePath = await _createArchive(workDir);
      } on BackupException catch (e) {
        throw MessageException(_message(e.failure));
      }
      return deliver(archivePath);
    });
  }

  String _message(BackupFailure failure) => switch (failure) {
    BackupFailure.invalid => currentAppLocalizations.invalidBackupFile,
    BackupFailure.newerVersion =>
      currentAppLocalizations.backupFromNewerVersion,
    BackupFailure.tooLarge => currentAppLocalizations.backupTooLarge,
  };

  Future<bool> restore(RestoreOption option, BackupFetch fetch) {
    return _withWorkDir((workDir) async {
      final archivePath = await fetch(join(workDir, 'download.zip'));
      if (archivePath == null) {
        return false;
      }
      final stagingDirPath = join(workDir, 'staging');
      final MigrationData data;
      try {
        data = await restoreTask((
          archivePath: archivePath,
          stagingDirPath: stagingDirPath,
        ));
      } on BackupException catch (e) {
        throw MessageException(_message(e.failure));
      }
      await applyRestore(data, option, stagingDirPath: stagingDirPath);
      return true;
    });
  }

  Future<bool> _withWorkDir(Future<bool> Function(String workDir) run) async {
    final workDir = Directory(join(await appPath.tempPath, 'backup$uniqueId'));
    await workDir.create(recursive: true);
    var keepRecoveryFiles = false;
    try {
      return await run(workDir.path);
    } on _RestoreRollbackFailure catch (error) {
      keepRecoveryFiles = true;
      throw MessageException(
        currentAppLocalizations.restoreRollbackFailed(error.directory),
      );
    } finally {
      if (!keepRecoveryFiles) {
        await workDir.safeDelete(recursive: true);
        await _discardLegacyStaging();
      }
    }
  }

  /// Earlier versions staged restores in the home directory and never removed
  /// the downloaded archive.
  Future<void> _discardLegacyStaging() async {
    final homeDirPath = await appPath.homeDirPath;
    await File(join(homeDirPath, 'backup.zip')).safeDelete();
    await Directory(join(homeDirPath, 'restore')).safeDelete(recursive: true);
  }

  Future<List<String>> _manifest() async {
    final (profileIds, scriptIds, providers, mitmModules) = await (
      database.profilesDao.query().map((item) => item.id).get(),
      database.scriptsDao.query().map((item) => item.id).get(),
      database.clashProvidersDao.query().get(),
      database.mitmModulesDao.query().get(),
    ).wait;
    return BackupEntries.of(
      profileIds: profileIds,
      scriptIds: scriptIds,
      providers: providers,
      mitmModules: mitmModules,
    );
  }

  /// The rows and the files they name must come from one state: a profile
  /// deleted or imported while the archive is written would leave a row
  /// without its YAML (#77). The list is read before the snapshot and again
  /// after the files are in; when it moved, the backup is taken again.
  Future<String> _createArchive(String workDir) async {
    final databaseSnapshotPath = join(workDir, backupDatabaseName);
    final archivePath = join(workDir, 'backup.zip');
    for (var attempt = 1; ; attempt++) {
      await File(databaseSnapshotPath).safeDelete();
      await File(archivePath).safeDelete();
      final entries = await _manifest();
      await database.customStatement('VACUUM INTO ?', [databaseSnapshotPath]);
      final configMap = ref.read(configProvider).toJson();
      configMap['version'] = await preferences.getVersion();
      await backupTask((
        archivePath: archivePath,
        configMap: configMap,
        databaseSnapshotPath: databaseSnapshotPath,
        homeDirPath: await appPath.homeDirPath,
        entries: entries,
      ));
      if (listEquals(entries, await _manifest())) return archivePath;
      if (attempt == 3) {
        final zh = currentAppLocalizations.localeName.startsWith('zh');
        throw MessageException(
          zh
              ? '备份时订阅还在变化，请稍后再试'
              : 'Profiles kept changing during the backup; try again shortly',
        );
      }
    }
  }

  @visibleForTesting
  Future<void> applyRestore(
    MigrationData data,
    RestoreOption option, {
    String? stagingDirPath,
  }) async {
    final configMap = data.configMap;
    final config = option == RestoreOption.onlyProfiles || configMap == null
        ? null
        : Config.fromJson(configMap);
    final isOverride =
        ref.read(appSettingProvider).restoreStrategy ==
        RestoreStrategy.override;
    final previousProviders = await database.clashProvidersDao.query().get();
    final setup = ref.read(setupActionProvider.notifier);
    if (setup.wantsRunning &&
        (!await setup.setRunning(false) || setup.wantsRunning)) {
      throw MessageException(currentAppLocalizations.restoreStopFailed);
    }
    final journal = stagingDirPath == null
        ? null
        : await _copyStagedFiles(data, stagingDirPath);
    try {
      await database.restore(
        data.profiles,
        data.scripts,
        data.rules,
        data.disabledRules,
        data.proxyGroups,
        clashProviders: data.clashProviders,
        customProxies: data.customProxies,
        proxyDialers: data.proxyDialers,
        mitmModules: data.mitmModules,
        isOverride: isOverride,
        allowEmptyOverride: data.hasDatabaseSnapshot,
        commitMark: journal?.id,
      );
    } catch (_) {
      if (journal != null && !await journal.journal.rollBack()) {
        throw _RestoreRollbackFailure(journal.journal.dirPath);
      }
      rethrow;
    }
    if (journal != null) {
      await journal.journal.finish();
      await database.forgetRestoreMark(journal.id);
    }
    await _clearReplacedProviderCaches(previousProviders);
    await _clearOutdatedCompiledRuleSets(data.clashProviders);
    final profiles = await database.profilesDao.query().get();
    final selected = config == null
        ? ref.read(currentProfileIdProvider)
        : config.currentProfileId;
    final selectedId = selected == null || profiles.getProfile(selected) != null
        ? selected
        : profiles.firstOrNull?.id;
    if (config == null) {
      ref.read(currentProfileIdProvider.notifier).value = selectedId;
    } else {
      // A desktop backup carries no package lists; the apps picked here stay.
      final accessControlProps = config.vpnProps.accessControlProps.hasPackages
          ? config.vpnProps.accessControlProps
          : ref.read(vpnSettingProvider).accessControlProps;
      writeConfig(
        ref,
        config.copyWith(
          currentProfileId: selectedId,
          davProps: config.davProps ?? ref.read(davSettingProvider),
          vpnProps: config.vpnProps.copyWith(
            accessControlProps: accessControlProps,
          ),
        ),
      );
      if (unusableMixedPort(configMap?['patchClashConfig']) case final value?) {
        dialogs.showMixedPortReset(value, config.patchClashConfig.mixedPort);
      }
    }
    final subscription = ref.container.listen(profilesProvider, (_, _) {});
    try {
      ref.invalidate(profilesStreamProvider);
      await ref.read(profilesStreamProvider.future);
      await _restoreMitmModules();
      if (!await setup.fullSetup()) {
        throw MessageException(currentAppLocalizations.restoreApplyFailed);
      }
    } finally {
      subscription.close();
    }
  }

  Future<void> _restoreMitmModules() async {
    final action = ref.read(mitmModulesActionProvider.notifier);
    await action.recheckConsent();
    await action.clean();
    if (ref.mounted) {
      unawaited(action.autoUpdate());
    }
  }

  /// The files go in before the rows that name them. The journal keeps the
  /// files they replace in the data directory until the rows are committed,
  /// so a failure now or a process killed before the commit (see
  /// [recoverInterruptedRestore]) takes them back out.
  Future<({RestoreJournal journal, String id})> _copyStagedFiles(
    MigrationData data,
    String stagingDirPath,
  ) async {
    final journal = RestoreJournal(await appPath.homeDirPath);
    // One left by a restore that could not put its files back: try again first.
    if (await recoverInterruptedRestore() == RestoreRecovery.failed) {
      throw _RestoreRollbackFailure(journal.dirPath);
    }
    final id = RestoreJournal.newId();
    final entries = <String>[];
    for (final entry in BackupEntries.ofData(data)) {
      if (await File(BackupEntries.resolve(stagingDirPath, entry)).exists()) {
        entries.add(entry);
      }
    }
    await journal.begin(id, entries);
    try {
      for (final entry in entries) {
        await journal.publish(
          entry,
          BackupEntries.resolve(stagingDirPath, entry),
        );
      }
    } catch (_) {
      if (!await journal.rollBack()) {
        throw _RestoreRollbackFailure(journal.dirPath);
      }
      rethrow;
    }
    return (journal: journal, id: id);
  }

  Future<void> _clearReplacedProviderCaches(
    List<ClashProvider> previousProviders,
  ) async {
    final kept = (await database.clashProvidersDao.fileNames().get()).toSet();
    for (final provider in previousProviders) {
      if (kept.contains(provider.fileName)) {
        continue;
      }
      await File(await provider.path).safeDelete();
      await File(await provider.compiledPath).safeDelete();
    }
  }

  /// A restored source outdates the mrs compiled from the one it replaced.
  Future<void> _clearOutdatedCompiledRuleSets(
    List<ClashProvider> restored,
  ) async {
    for (final provider in restored) {
      if (!provider.isRemote) {
        await File(await provider.compiledPath).safeDelete();
      }
    }
  }
}
