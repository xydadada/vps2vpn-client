part of '../action.dart';

class _ProfileSuperseded implements Exception {}

@Riverpod(keepAlive: true)
class ProfilesAction extends _$ProfilesAction {
  final Map<int, Future<void>> _profileUpdates = {};
  final _manualWrites = <int, Object>{};
  final _sourceEdits = <int, Object>{};

  @visibleForTesting
  final autoUpdateBackoff = AutoUpdateBackoff();

  /// How long an import waits for a Core that is still starting.
  @visibleForTesting
  static Duration coreStartWait = const Duration(seconds: 30);

  CoreController get _core => ref.read(coreHandlerProvider);

  @override
  void build() {}

  void updateCurrentSelectedMap(String groupName, String proxyName) {
    final currentProfile = ref.read(currentProfileProvider);
    if (currentProfile != null &&
        currentProfile.selectedMap[groupName] != proxyName) {
      final selectedMap = Map<String, String>.from(currentProfile.selectedMap)
        ..[groupName] = proxyName;
      ref
          .read(profilesProvider.notifier)
          .put(currentProfile.copyWith(selectedMap: selectedMap));
    }
  }

  /// An empty [proxyName] forgets the group's pick.
  void setSelection(int profileId, String groupName, String proxyName) {
    final profile = ref.read(profilesProvider).getProfile(profileId);
    if (profile == null ||
        (profile.selectedMap[groupName] ?? '') == proxyName) {
      return;
    }
    final selectedMap = Map<String, String>.from(profile.selectedMap);
    if (proxyName.isEmpty) {
      selectedMap.remove(groupName);
    } else {
      selectedMap[groupName] = proxyName;
    }
    ref
        .read(profilesProvider.notifier)
        .put(profile.copyWith(selectedMap: selectedMap));
  }

  Future<void> deleteProfile(int id) async {
    final currentProfileId = ref.read(currentProfileIdProvider);
    if (currentProfileId == id) {
      final remaining = [
        for (final profile in ref.read(profilesProvider))
          if (profile.id != id) profile,
      ];
      if (remaining.isNotEmpty) {
        ref.read(currentProfileIdProvider.notifier).value = remaining.first.id;
      } else {
        ref.read(currentProfileIdProvider.notifier).value = null;
        try {
          await ref.read(setupActionProvider.notifier).setRunning(false);
        } catch (error) {
          commonPrint.log(
            'deleteProfile($id) stop failed: $error',
            logLevel: coreFailureLogLevel(error),
          );
        }
      }
    }
    await ref.read(profilesProvider.notifier).del(id);
    ref.read(vpsProfileHealthProvider.notifier).forget(id);
    await clearEffect(id);
  }

  Future<String?> validateConfigWithData(List<int> data) async {
    await _whileCoreStarts();
    return _core.validateConfigWithData(data);
  }

  Future<String?> _validateProfile(String path, String ageSecretKey) async {
    await _whileCoreStarts();
    return _core.validateProfile(path, ageSecretKey);
  }

  /// The Core reads only files below the home it is given at init (#177),
  /// so a file handed to it while it is still starting is refused as outside
  /// that home: a link imported at launch waits for the start to end first,
  /// at most [coreStartWait].
  Future<void> _whileCoreStarts() async {
    if (ref.read(coreStatusProvider) != CoreStatus.connecting) return;
    final started = Completer<void>();
    final subscription = ref.container.listen(coreStatusProvider, (_, next) {
      if (next != CoreStatus.connecting && !started.isCompleted) {
        started.complete();
      }
    });
    try {
      if (ref.read(coreStatusProvider) != CoreStatus.connecting) return;
      await started.future.timeout(coreStartWait, onTimeout: () {});
    } finally {
      subscription.close();
    }
  }

  Future<void> autoUpdateProfiles() async {
    for (final id in [
      for (final profile in ref.read(profilesProvider)) profile.id,
    ]) {
      final profile = ref.read(profilesProvider).getProfile(id);
      if (profile == null || !profile.autoUpdate) continue;
      if (!isDueSince(profile.lastUpdateDate, profile.autoUpdateDuration) ||
          profile.type != ProfileType.url ||
          !autoUpdateBackoff.isDue(id)) {
        continue;
      }
      try {
        await updateProfile(profile);
      } catch (e) {
        commonPrint.log(
          'autoUpdateProfiles($id) failed '
          '${autoUpdateBackoff.failures(id) + 1} time(s): ${compactError(e)}',
          logLevel: LogLevel.warning,
        );
        if (autoUpdateBackoff.fail(id)) {
          final label = ref.read(profilesProvider.notifier).labeled(profile);
          dialogs.showBanner(
            currentAppLocalizations.subscriptionUpdateKeptLast(label.realLabel),
          );
        }
      }
    }
  }

  void putProfile(Profile profile, {bool select = false}) {
    ref.read(profilesProvider.notifier).put(profile);
    if (!select && ref.read(currentProfileIdProvider) != null) return;
    ref.read(currentProfileIdProvider.notifier).value = profile.id;
  }

  /// A file saved in the editor supersedes even same-URL downloads that
  /// started or queued before it. A later explicit refresh is still allowed.
  void putEditedFile(Profile profile) {
    if (_profileUpdates.containsKey(profile.id)) {
      _manualWrites[profile.id] = Object();
    }
    putProfile(profile);
  }

  Future<List<Profile>> providerUsers(Profile profile) async {
    if (profile.type == ProfileType.custom) {
      return const [];
    }
    final users = await ref
        .read(clashProvidersActionProvider.notifier)
        .profilesReferencing(ProviderKind.proxy, profile.realLabel);
    return [
      for (final user in users)
        if (user.id != profile.id) user,
    ];
  }

  /// Where a profile's own group takes a name, the name stands for that group.
  Future<List<Profile>> proxyUsers(Set<String> names) async {
    final (ruleTargets, dialerTargets) = await (
      database.rulesDao.targetsNaming(names),
      database.proxyDialersDao.targetsNaming(names),
    ).wait;
    final users = <Profile>[];
    for (final profile in ref.read(profilesProvider)) {
      if (profile.type != ProfileType.custom) {
        continue;
      }
      final groups = await database.proxyGroupsDao.query(profile.id).get();
      final inUse = proxyNamesInUse(
        names.difference({for (final group in groups) group.name}),
        groups: groups,
        ruleTargets: ruleTargets[profile.id] ?? const {},
        dialerTargets: dialerTargets[profile.id] ?? const {},
        overrides: profile.overrides,
      );
      if (inUse.isNotEmpty) {
        users.add(profile);
      }
    }
    return users;
  }

  Future<Set<String>> groupsInUse(int profileId, Set<int> groupIds) async {
    final groups = await database.proxyGroupsDao.query(profileId).get();
    final names = {
      for (final group in groups)
        if (groupIds.contains(group.id)) group.name,
    };
    final (ruleTargets, dialerTargets) = await (
      database.rulesDao.targetsNaming(names),
      database.proxyDialersDao.targetsNaming(names),
    ).wait;
    return proxyNamesInUse(
      names,
      groups: groups.where((group) => !groupIds.contains(group.id)),
      ruleTargets: ruleTargets[profileId] ?? const {},
      dialerTargets: dialerTargets[profileId] ?? const {},
      overrides:
          ref.read(profilesProvider).getProfile(profileId)?.overrides ??
          const ProfileOverrides(),
    );
  }

  Future<void> updateProfiles() => globalState.batchRun(
    [
      for (final profile in ref.read(profilesProvider))
        if (profile.type == ProfileType.url) profile,
    ],
    (profile) async {
      final current = ref.read(profilesProvider).getProfile(profile.id);
      if (current == null || current.type != ProfileType.url) return;
      await updateProfile(current, showLoading: true);
    },
    label: (profile) => profile.realLabel,
    concurrency: 1,
    tag: null,
  );

  /// Fetches the subscription again from its source as stored now: a queued
  /// refresh that captured an older link never brings that link back (#79).
  Future<void> updateProfile(Profile profile, {bool showLoading = false}) =>
      _updateProfile(profile, showLoading: showLoading);

  /// An explicit new link or key: the other edits are kept at once, while
  /// the new source is only saved together with content fetched from it, so
  /// a link that brings nothing usable leaves the old link and its YAML.
  /// Returns false if the download was discarded.
  Future<bool> changeProfileSource(
    Profile profile, {
    bool showLoading = false,
  }) => _updateProfile(profile, showLoading: showLoading, sourceEdit: true);

  /// Like [updateProfile], but says whether new content was actually
  /// committed: false when the profile was deleted or its source changed
  /// while it downloaded, so nothing may be acknowledged for it.
  Future<bool> updateProfileApplied(Profile profile) => _updateProfile(profile);

  /// An old queued snapshot must not become another credential edit.
  Future<void> refreshProfileSource(Profile profile) =>
      _updateProfile(profile, sourceOnly: true);

  void Function() _commitGuard(Profile existing, {Object? edit}) {
    final owner = ref.read(profilesProvider.notifier);
    final id = existing.id;
    final source = owner.sourceIdentity(id);
    final manual = _manualWrites[id];
    return () {
      final latest = ref.mounted
          ? ref.read(profilesProvider).getProfile(id)
          : null;
      if (latest == null ||
          (edit != null && !identical(_sourceEdits[id], edit)) ||
          !identical(manual, _manualWrites[id]) ||
          source == null ||
          !identical(source, owner.sourceIdentity(id)) ||
          latest.type != existing.type ||
          latest.url != existing.url ||
          latest.ageSecretKey != existing.ageSecretKey) {
        throw _ProfileSuperseded();
      }
    };
  }

  Future<bool> _updateProfile(
    Profile profile, {
    bool showLoading = false,
    bool sourceOnly = false,
    bool sourceEdit = false,
  }) {
    final owner = ref.read(profilesProvider.notifier);
    final source = owner.sourceIdentity(profile.id);
    final manual = _manualWrites[profile.id];
    final beforeEdit = sourceEdit
        ? ref.read(profilesProvider).getProfile(profile.id)
        : null;
    if (sourceEdit && beforeEdit == null) return Future.value(false);
    final edit = sourceEdit ? Object() : null;
    if (edit != null) _sourceEdits[profile.id] = edit;
    bool sameSource() =>
        ref.mounted &&
        source != null &&
        identical(owner.sourceIdentity(profile.id), source);

    final previous = _profileUpdates[profile.id];
    final completer = Completer<void>();
    _profileUpdates[profile.id] = completer.future;
    final operation = showLoading
        ? ref.read(updatingKeysProvider.notifier).start(profile.updatingKey)
        : null;
    return () async {
      var applied = false;
      try {
        if (previous != null) {
          await previous.catchError((Object _) {});
        }
        if (!identical(manual, _manualWrites[profile.id])) {
          if (sourceOnly) throw StateError('Subscription file changed');
          return false;
        }
        if (sourceOnly &&
            (!sameSource() ||
                ref.read(profilesProvider).getProfile(profile.id)?.url !=
                    profile.url)) {
          throw StateError('Subscription source changed');
        }
        if (edit != null &&
            (!sameSource() || !identical(_sourceEdits[profile.id], edit))) {
          return false;
        }
        final existing = ref.read(profilesProvider).getProfile(profile.id);
        if (existing == null) {
          return false;
        }
        final sourceChanged =
            existing.url != profile.url ||
            existing.ageSecretKey != profile.ageSecretKey;
        final Profile target;
        if (sourceChanged && beforeEdit != null) {
          // Apply only editor fields that did not change while queued.
          final keepInterval =
              existing.autoUpdateDuration != beforeEdit.autoUpdateDuration ||
              existing.userAutoUpdateDuration !=
                  beforeEdit.userAutoUpdateDuration;
          final edited = existing.copyWith(
            label: existing.label == beforeEdit.label
                ? profile.label
                : existing.label,
            autoUpdate: existing.autoUpdate == beforeEdit.autoUpdate
                ? profile.autoUpdate
                : existing.autoUpdate,
            autoUpdateDuration: keepInterval
                ? existing.autoUpdateDuration
                : profile.autoUpdateDuration,
            userAutoUpdateDuration: keepInterval
                ? existing.userAutoUpdateDuration
                : profile.userAutoUpdateDuration,
          );
          if (edited != existing) owner.put(edited);
          target = edited.copyWith(
            url: profile.url,
            ageSecretKey: profile.ageSecretKey,
          );
        } else {
          target = existing;
        }
        final checkCommit = _commitGuard(existing, edit: edit);
        // vps2vpn: the subscription card says what the update brought.
        final health = ref.read(vpsProfileHealthProvider.notifier);
        final before = await vpsReadSnapshot(target.id);
        final Profile updated;
        try {
          checkCommit();
          updated = await target.update(
            validate: _validateProfile,
            checkCommit: checkCommit,
          );
          checkCommit();
        } on _ProfileSuperseded {
          if (sourceOnly) throw StateError('Subscription source changed');
          return false;
        } catch (e) {
          if (!identical(manual, _manualWrites[profile.id])) {
            if (sourceOnly) throw StateError('Subscription file changed');
            return false;
          }
          final saved = ref.read(profilesProvider).getProfile(target.id);
          if (!(sourceEdit && sourceChanged) &&
              saved != null &&
              saved.url == target.url &&
              saved.ageSecretKey == target.ageSecretKey) {
            health.failed(target.id, e, vpsUpdateErrorText(e));
          }
          rethrow;
        }
        final latest = ref.read(profilesProvider).getProfile(target.id)!;
        final newProfile = latest
            .withUpdate(target: target, updated: updated)
            .copyWith(url: target.url, ageSecretKey: target.ageSecretKey);
        ref.read(profilesProvider.notifier).put(newProfile);
        applied = true;
        autoUpdateBackoff.succeed(target.id);
        await health.succeeded(target.id, before);
        if (target.id == ref.read(currentProfileIdProvider)) {
          ref
              .read(setupActionProvider.notifier)
              .applyProfileDebounce(silence: true);
        } else {
          final label = ref
              .read(profilesProvider.notifier)
              .labeled(newProfile)
              .realLabel;
          unawaited(
            ref.read(clashProvidersActionProvider.notifier).applyIfReferenced(
              ProviderKind.proxy,
              {label},
              force: true,
            ),
          );
        }
        return applied;
      } finally {
        if (edit != null && identical(_sourceEdits[profile.id], edit)) {
          _sourceEdits.remove(profile.id);
        }
        if (identical(_profileUpdates[profile.id], completer.future)) {
          unawaited(_profileUpdates.remove(profile.id));
          _manualWrites.remove(profile.id);
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
        if (operation != null) {
          ref
              .read(updatingKeysProvider.notifier)
              .stop(profile.updatingKey, operation);
        }
      }
    }();
  }

  /// A setup's first download, queued so a URL changed meanwhile wins.
  Future<Profile?> downloadMissingProfile(Profile profile) async {
    if (!await profile.waitsForFirstDownload) {
      return null;
    }
    final previous = _profileUpdates[profile.id];
    final completer = Completer<void>();
    _profileUpdates[profile.id] = completer.future;
    try {
      if (previous != null) {
        await previous.catchError((Object _) {});
      }
      final target = ref.read(profilesProvider).getProfile(profile.id);
      if (target == null) return null;
      final manual = _manualWrites[target.id];
      final checkCommit = _commitGuard(target);
      if (!await target.waitsForFirstDownload) return target;
      final Profile updated;
      try {
        checkCommit();
        updated = await target.update(
          validate: _validateProfile,
          checkCommit: checkCommit,
        );
        checkCommit();
      } catch (error) {
        // A failed old request must not reject a file saved while it ran.
        if (error is! _ProfileSuperseded &&
            identical(manual, _manualWrites[target.id])) {
          rethrow;
        }
        return ref.mounted
            ? ref.read(profilesProvider).getProfile(target.id)
            : null;
      }
      final latest = ref.read(profilesProvider).getProfile(target.id)!;
      final newProfile = latest.withUpdate(target: target, updated: updated);
      ref.read(profilesProvider.notifier).put(newProfile);
      return newProfile;
    } finally {
      if (identical(_profileUpdates[profile.id], completer.future)) {
        unawaited(_profileUpdates.remove(profile.id));
        _manualWrites.remove(profile.id);
      }
      completer.complete();
    }
  }

  /// [use] switches to the new subscription; without it the one in use stays,
  /// and only a first subscription is used at once.
  Future<Profile?> addProfileFormFile({bool use = false}) async {
    final platformFile = await globalState.safeRun(picker.pickerFile);
    if (platformFile == null) return null;
    final bytes = await platformFile.readBytes();
    globalState.navigatorKey.currentState?.popUntil((route) => route.isFirst);
    ref.read(currentPageLabelProvider.notifier).toProfiles();
    final profile = await globalState.loadingRun(
      tag: LoadingTag.profiles,
      () => _withAgeSecretKey(
        Profile.normal(label: platformFile.name),
        (profile) => profile.saveFile(bytes, validate: _validateProfile),
      ),
      title: currentAppLocalizations.addProfile,
    );
    if (profile != null) {
      putProfile(profile, select: use);
    }
    return profile;
  }

  int addCustomProfile(String label) {
    final profile = Profile.custom(label: label);
    putProfile(profile);
    return profile.id;
  }

  void touchProfile(int id) {
    final profile = ref.read(profilesProvider).getProfile(id);
    if (profile == null) return;
    ref
        .read(profilesProvider.notifier)
        .put(profile.copyWith(lastUpdateDate: DateTime.now()));
  }

  Future<CustomProfileImport> readCustomImport(
    int profileId,
    Uint8List bytes,
  ) async {
    final profiles = ref.read(profilesProvider);
    final (ruleProviders, proxies, groupNames) = await (
      database.clashProvidersDao.query().get(),
      database.customProxiesDao.query().get(),
      database.proxyGroupsDao.names(except: profileId).get(),
    ).wait;
    final CustomImportApp app = (
      profileLabels: {
        for (final profile in profiles) ...[profile.label, profile.realLabel],
      },
      profileSources: {
        for (final profile in profiles)
          if (profile.type == ProfileType.url)
            (url: profile.url, ageSecretKey: profile.ageSecretKey):
                profile.realLabel,
      },
      ruleProviderLabels: {
        for (final provider in ruleProviders) provider.label,
      },
      ruleProviderSources: {
        for (final provider in ruleProviders)
          if (provider.isRemote)
            (url: provider.url, ageSecretKey: ''): provider.label,
      },
      proxies: [for (final proxy in proxies) proxy.definition],
      groupNames: groupNames.toSet(),
    );
    try {
      return await compute(readCustomProfileImport, (bytes: bytes, app: app));
    } on CustomImportException catch (error) {
      final appLocalizations = currentAppLocalizations;
      throw MessageException(switch (error.issue) {
        CustomImportIssue.unreadable => appLocalizations.importConfigInvalid,
        CustomImportIssue.ruleType => appLocalizations.failedItem(
          error.item,
          appLocalizations.ruleTextInvalid,
        ),
        CustomImportIssue.entry => appLocalizations.failedItem(
          error.item,
          error.detail,
        ),
      });
    }
  }

  /// [config] replaces what [profileId] holds. The providers it adds are saved
  /// before the groups and rules naming them, and loaded afterwards; the
  /// future completes once they have loaded.
  Future<void> importCustomProfile(int profileId, CustomProfileImport config) {
    final profiles = ref.read(profilesProvider.notifier);
    final clashProviders = ref.read(clashProvidersProvider.notifier);
    final loads = <({String label, Future<void> Function() load})>[];
    for (final (:label, :url, :ageSecretKey, :content)
        in config.proxyProviders) {
      final profile = Profile.normal(
        label: label,
        url: url,
      ).copyWith(ageSecretKey: ageSecretKey);
      profiles.put(profile);
      loads.add((
        label: label,
        load: url.isNotEmpty
            ? () => updateProfile(profile, showLoading: true)
            : () async => profiles.put(
                await profile.saveFile(
                  utf8.encode(content),
                  validate: _validateProfile,
                ),
              ),
      ));
    }
    for (final (:label, :url, ageSecretKey: _, :content)
        in config.ruleProviders) {
      final provider = ClashProvider.create(label: label, url: url);
      clashProviders.put(provider);
      loads.add((
        label: label,
        load: url.isNotEmpty
            ? () => ref
                  .read(resourcesActionProvider.notifier)
                  .updateRuleProvider(provider)
            : () => ref
                  .read(clashProvidersActionProvider.notifier)
                  .putProvider(provider, content: utf8.encode(content)),
      ));
    }
    final customProxies = ref.read(customProxiesProvider.notifier);
    customProxies.putAll([
      for (final definition in config.proxies)
        CustomProxy.fromDefinition(definition),
    ]);
    final proxyIds = {
      for (final proxy in customProxies.value) proxy.name: proxy.id,
    };
    ref.read(proxyGroupsProvider(profileId).notifier).setAll([
      for (final group in config.proxyGroups) group.copyWith(id: snowflake.id),
    ]);
    ref.read(profileRulesProvider(profileId).notifier).setAll([
      for (final rule in config.rules) rule.copyWith(id: snowflake.id),
    ]);
    ref.read(proxyDialersProvider(profileId).notifier).setAll({
      for (final MapEntry(:key, :value) in config.dialers.entries)
        ?proxyIds[key]: value,
    });
    profiles.updateProfile(
      profileId,
      (profile) => profile.copyWith(overrides: config.overrides),
    );
    return globalState.batchRun(
      loads,
      (item) => item.load(),
      label: (item) => item.label,
      concurrency: maxConcurrentImports,
      tag: null,
    );
  }

  void _showProfiles() {
    if (globalState.navigatorKey.currentState?.canPop() ?? false) {
      globalState.navigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
    ref.read(currentPageLabelProvider.notifier).value = PageLabel.profiles;
  }

  Future<void> addProfileFromLink(
    String link, {
    String? label,
    String ageSecretKey = '',
    bool use = false,
  }) async {
    await importProfileFromLink(
      link,
      label: label,
      ageSecretKey: ageSecretKey,
      use: use,
    );
  }

  /// [use] as in [addProfileFormFile], unless another subscription is picked
  /// while this one downloads.
  Future<Profile?> importProfileFromLink(
    String link, {
    String? label,
    String ageSecretKey = '',
    bool use = false,
  }) async {
    var select = use;
    final selection = ref.container.listen(currentProfileIdProvider, (_, _) {
      select = false;
    });
    try {
      _showProfiles();
      final profile = await globalState.loadingRun(
        tag: LoadingTag.profiles,
        () => link.isShareLink
            ? _fromShareLinks(Profile.normal(label: label), [link])
            : _withAgeSecretKey(
                Profile.normal(
                  label: label,
                  url: link,
                ).copyWith(ageSecretKey: ageSecretKey),
                _download,
              ),
        title: currentAppLocalizations.addProfile,
      );
      if (profile != null) {
        putProfile(profile, select: select);
      }
      return profile;
    } finally {
      selection.close();
    }
  }

  /// Ids are taken up front so the list keeps the order of [links]; the share
  /// links among them make up one profile, in the place of the first.
  Future<void> addProfilesFromLinks(List<String> links) async {
    _showProfiles();
    final shareLinks = [
      for (final link in links)
        if (link.isShareLink) link,
    ];
    await globalState.batchRun(
      [
        for (final link in links)
          if (!link.isShareLink)
            (profile: Profile.normal(url: link), shareLinks: const <String>[])
          else if (link == shareLinks.first)
            (profile: Profile.normal(), shareLinks: shareLinks),
      ],
      (item) async => putProfile(
        await (item.shareLinks.isEmpty
            ? _download(item.profile)
            : _fromShareLinks(item.profile, item.shareLinks)),
      ),
      label: (item) => item.shareLinks.firstOrNull ?? item.profile.url,
      concurrency: maxConcurrentImports,
      tag: LoadingTag.profiles,
    );
  }

  Future<Profile> _download(Profile profile) {
    return profile.update(validate: _validateProfile);
  }

  Future<Profile> _withAgeSecretKey(
    Profile profile,
    Future<Profile> Function(Profile profile) save,
  ) async {
    try {
      return await save(profile);
    } on AgeSecretKeyRequiredException {
      final key = (await dialogs.showAgeSecretKeyInput())?.trim();
      if (key == null || key.isEmpty) {
        rethrow;
      }
      return save(profile.copyWith(ageSecretKey: key));
    }
  }

  Future<Profile> _fromShareLinks(Profile profile, List<String> links) async {
    final appLocalizations = currentAppLocalizations;
    final decoded = await _core.decodeShareLinks(links);
    final taken = {...reservedCustomProxyNames};
    final proxies = <Map<String, dynamic>>[];
    for (final (index, definitions) in decoded.indexed) {
      if (definitions.isEmpty) {
        throw MessageException(
          links.length == 1
              ? appLocalizations.shareLinksInvalid
              : appLocalizations.shareLinkUnreadable(links[index]),
        );
      }
      for (final definition in definitions) {
        final name = freeProxyName(linkProxyName(definition), taken);
        proxies.add({...definition, 'name': name});
      }
    }
    final first = proxies.first['name'] as String;
    final label = proxies.length == 1
        ? first
        : appLocalizations.proxiesProfileLabel(first, proxies.length);
    final config = await encodeYamlTask({'proxies': proxies});
    return profile
        .copyWith(label: profile.label.takeFirstValid([label]))
        .saveFile(
          utf8.encode(config),
          validate: (path, _) async {
            await _whileCoreStarts();
            return _core.validateConfig(path);
          },
        );
  }

  Future<void> addProfileFormQrCode() async {
    final url = await globalState.safeRun(picker.pickerConfigQRCode);
    if (url == null) return;
    unawaited(addProfileFromLink(url));
  }

  Future<void> clearEffect(int profileId) async {
    final profilePath = await appPath.getProfilePath(profileId.toString());
    final profileFile = File(profilePath);
    final isExists = await profileFile.exists();
    if (isExists) {
      await profileFile.safeDelete(recursive: true);
    }
    try {
      await _core.clearEffect(profileId);
    } catch (error) {
      commonPrint.log(
        'clearEffect($profileId) failed: $error',
        logLevel: coreFailureLogLevel(error),
      );
      try {
        final providersRoot = await appPath.getProvidersRootPath();
        await Directory(
          join(providersRoot, profileId.toString()),
        ).safeDelete(recursive: true);
      } catch (fallbackError) {
        commonPrint.log(
          'clearEffect($profileId) local cleanup failed: $fallbackError',
          logLevel: LogLevel.warning,
        );
      }
    }
  }
}
