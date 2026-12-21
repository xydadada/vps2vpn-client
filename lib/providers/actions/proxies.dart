part of '../action.dart';

class _DelayTestTarget {
  _DelayTestTarget({
    required this.proxyName,
    required this.testUrl,
    required this.key,
  });

  final String proxyName;
  final String testUrl;
  final String key;
}

typedef _DelayTestBatch = ({List<Proxy> proxies, String? testUrl});

class _DelayTestJob {
  _DelayTestJob(this.targets, this.timeout, {this.diagnostic = false})
    : held = {for (final target in targets) target.key};

  final List<_DelayTestTarget> targets;

  final Set<String> held;
  final Set<String> retired = {};
  final Duration timeout;
  final bool diagnostic;
  final Set<String> startedOnDispatch = {};
  bool cancelled = false;
}

@Riverpod(keepAlive: true)
class ProxiesAction extends _$ProxiesAction {
  CoreController get _core => ref.read(coreHandlerProvider);

  final TaskPool _delayTestPool = TaskPool(maxConcurrentDelayTests);

  final List<_DelayTestJob> _delayTestJobs = [];
  int _visibleGroupPriority = 0;

  Map<String, (String?, String?, String?)>? _snapshotNodes;

  final List<Delay> _bufferedDelays = [];

  final List<String> _bufferedStarts = [];

  final List<String> _bufferedFinishes = [];

  Timer? _delayFlushTimer;

  final Map<String, String> _pendingSelectedRollback = {};

  final Map<String, Object> _proxySelectionIntents = {};

  int _groupRefresh = 0;

  @override
  void build() {
    ref.onDispose(() {
      _delayFlushTimer?.cancel();
      _cancelProxySelections();
    });
    ref.listen(currentProfileIdProvider, (_, _) {
      _groupRefresh++;
      _snapshotNodes = null;
      _cancelProxySelections();
    });
    ref.listen(coreStatusProvider, (_, next) {
      if (next != CoreStatus.connected) {
        _groupRefresh++;
        _snapshotNodes = null;
        cancelDelayTests();
      }
    });
  }

  void cancelDelayTests() {
    for (final job in _delayTestJobs) {
      job.cancelled = true;
      job.held.clear();
    }
    _delayFlushTimer?.cancel();
    _delayFlushTimer = null;
    _bufferedDelays.clear();
    _bufferedStarts.clear();
    _bufferedFinishes.clear();
    ref.read(pendingDelayTestsProvider.notifier).clear();
  }

  void _scheduleDelayFlush() {
    _delayFlushTimer ??= Timer(renderThrottleDuration, _flushDelayResults);
  }

  void _flushDelayResults() {
    _delayFlushTimer?.cancel();
    _delayFlushTimer = null;
    if (_bufferedDelays.isNotEmpty) {
      final delays = List.of(_bufferedDelays);
      _bufferedDelays.clear();
      ref.read(delayDataSourceProvider.notifier).setDelays(delays);
    }
    if (_bufferedStarts.isNotEmpty || _bufferedFinishes.isNotEmpty) {
      final started = List.of(_bufferedStarts);
      final finished = List.of(_bufferedFinishes);
      _bufferedStarts.clear();
      _bufferedFinishes.clear();
      ref
          .read(pendingDelayTestsProvider.notifier)
          .apply(started: started, finished: finished);
    }
  }

  void updateGroupsDebounce([Duration? duration]) {
    final revision = _groupRefresh;
    debouncer.call(FunctionTag.updateGroups, () async {
      if (ref.mounted && revision == _groupRefresh) await updateGroups();
    }, duration: duration);
  }

  void changeProxyDebounce(String groupName, String proxyName) {
    if (!ref.mounted) return;
    final intent = _beginProxySelection(groupName, proxyName);
    debouncer.call((FunctionTag.changeProxy, groupName), () async {
      if (!_ownsProxySelection(groupName, intent)) return;
      await _changeProxy(groupName, proxyName, intent);
      if (_ownsProxySelection(groupName, intent)) {
        updateGroupsDebounce();
      }
    });
  }

  Object _beginProxySelection(String groupName, String proxyName) {
    debouncer.cancel((FunctionTag.changeProxy, groupName));
    final intent = Object();
    _proxySelectionIntents[groupName] = intent;
    _pendingSelectedRollback.putIfAbsent(
      groupName,
      () => _currentSelectedName(groupName),
    );
    ref
        .read(profilesActionProvider.notifier)
        .updateCurrentSelectedMap(groupName, proxyName);
    return intent;
  }

  bool _ownsProxySelection(String groupName, Object intent) {
    return ref.mounted && identical(_proxySelectionIntents[groupName], intent);
  }

  void _cancelProxySelections() {
    for (final groupName in _proxySelectionIntents.keys) {
      debouncer.cancel((FunctionTag.changeProxy, groupName));
    }
    _proxySelectionIntents.clear();
    _pendingSelectedRollback.clear();
  }

  String _currentSelectedName(String groupName) {
    return ref.read(currentProfileProvider)?.selectedMap[groupName] ?? '';
  }

  Future<void> updateGroups() async {
    final revision = ++_groupRefresh;
    final setup = ref.read(setupActionProvider.notifier);
    if (!setup._canReadGroups) return;
    final profile = groupProfileKey(ref.read(currentProfileProvider));
    bool current() =>
        ref.mounted &&
        revision == _groupRefresh &&
        setup._canReadGroups &&
        profile == groupProfileKey(ref.read(currentProfileProvider));
    try {
      final snapshot = await retry<ProxyGroupSnapshot?>(
        task: () async {
          if (!current()) return null;
          final sortType = ref.read(
            proxiesStyleSettingProvider.select((state) => state.sortType),
          );
          final delayMap = ref.read(delayDataSourceProvider);
          final testUrl = ref.read(
            patchClashConfigProvider.select((state) => state.testUrl),
          );
          final selectedMap = ref.read(
            currentProfileProvider.select((state) => state?.selectedMap ?? {}),
          );
          try {
            return await _core.getProxiesGroups(
              selectedMap: selectedMap,
              sortType: sortType,
              delayMap: delayMap,
              defaultTestUrl: testUrl,
            );
          } catch (e) {
            commonPrint.log(
              'updateGroups error: $e',
              logLevel: coreFailureLogLevel(e),
            );
            return null;
          }
        },
        retryIf: (res) => current() && (res == null || res.groups.isEmpty),
      );
      if (!current()) return;
      if (snapshot != null && snapshot.groups.isNotEmpty) {
        // The Core also knows about nodes outside the displayed groups.
        final previous = _snapshotNodes;
        final nodes = {
          for (final MapEntry(:key, :value) in snapshot.data.proxies.entries)
            key: (
              value['type'] as String?,
              value['provider-name'] as String?,
              value['endpoint-tag'] as String?,
            ),
        };
        _snapshotNodes = nodes;
        bool stillActive(String name) {
          final node = nodes[name];
          final old = previous?[name];
          return node != null && (old == null || old == node);
        }

        for (final job in _delayTestJobs) {
          for (final target in job.targets) {
            if (job.held.contains(target.key) &&
                !stillActive(target.proxyName)) {
              job.retired.add(target.key);
            }
          }
        }
        _bufferedDelays.removeWhere((delay) => !stillActive(delay.name));
        ref.read(delayDataSourceProvider.notifier).retainProxies(stillActive);
      }
      ref.read(groupsProvider.notifier).value = ProfileGroups(
        profile,
        snapshot?.groups ?? [],
      );
      ensureGlobalOutbound();
    } catch (e) {
      // The Core failure path already runs inside the retry task above; a
      // throw here only means ref.read hit a disposed container or the
      // groupsProvider write itself failed.
      commonPrint.log(
        'updateGroups failed: $e',
        logLevel: coreFailureLogLevel(e),
      );
    }
  }

  /// The Core's GLOBAL starts on DIRECT; unpicked, it takes the main selector.
  void ensureGlobalOutbound() {
    final global = GroupName.GLOBAL.name;
    if (!ref.mounted ||
        ref.read(patchClashConfigProvider).mode != Mode.global ||
        _currentSelectedName(global).isNotEmpty) {
      return;
    }
    final groups = ref.read(groupsProvider);
    if (groups is ProfileGroups &&
        groups.profile != groupProfileKey(ref.read(currentProfileProvider))) {
      return;
    }
    final members = {
      for (final proxy in groups.getGroup(global)?.all ?? const <Proxy>[])
        proxy.name,
    };
    String? fallback;
    for (final group in groups) {
      if (group.type != GroupType.Selector ||
          group.hidden == true ||
          group.name == global ||
          !members.contains(group.name)) {
        continue;
      }
      final first = group.all.firstOrNull?.name;
      if (first == vpsSmartGroupName) {
        changeProxyDebounce(global, group.name);
        return;
      }
      if (first == null ||
          const {
            'DIRECT',
            'REJECT',
            'REJECT-DROP',
            'PASS',
            'COMPATIBLE',
          }.contains(first.trim().toUpperCase())) {
        continue;
      }
      fallback ??= group.name;
    }
    if (fallback != null) changeProxyDebounce(global, fallback);
  }

  void updateCurrentGroupName(String groupName) {
    final profile = ref.read(currentProfileProvider);
    if (profile == null || profile.currentGroupName == groupName) return;
    ref
        .read(profilesProvider.notifier)
        .put(profile.copyWith(currentGroupName: groupName));
  }

  void updateCurrentUnfoldSet(Set<String> value) {
    final currentProfile = ref.read(currentProfileProvider);
    if (currentProfile == null) return;
    ref
        .read(profilesProvider.notifier)
        .put(currentProfile.copyWith(unfoldSet: value));
  }

  void setDelay(Delay delay) {
    // A provider refresh can overtake a health event already queued for IPC.
    final endpoint = _snapshotNodes?[delay.name]?.$3;
    if (delay.endpointTag != null &&
        endpoint != null &&
        delay.endpointTag != endpoint) {
      return;
    }
    if (_delayTestJobs.isNotEmpty) {
      final key = delayTestKey(delay.url, delay.name);
      if (_delayTestJobs.any((job) => job.retired.contains(key))) return;
    }
    _bufferDelay(delay);
  }

  void _bufferDelay(Delay delay) {
    if (_snapshotNodes?.containsKey(delay.name) == false) return;
    _bufferedDelays.add(delay);
    _scheduleDelayFlush();
  }

  Future<void> changeProxy({
    required String groupName,
    required String proxyName,
  }) async {
    if (!ref.mounted) return;
    final intent = _beginProxySelection(groupName, proxyName);
    await _changeProxy(groupName, proxyName, intent);
  }

  Future<void> _changeProxy(
    String groupName,
    String proxyName,
    Object intent,
  ) async {
    final profilesAction = ref.read(profilesActionProvider.notifier);
    final rollbackName = _pendingSelectedRollback[groupName]!;
    final ChangeProxyResult result;
    try {
      result = await _core.changeProxy(
        ChangeProxyParams(groupName: groupName, proxyName: proxyName),
      );
      if (result.message.isNotEmpty) {
        throw MessageException(result.message);
      }
    } catch (error) {
      commonPrint.log(
        'changeProxy($groupName -> $proxyName) failed: $error',
        logLevel: coreFailureLogLevel(error),
      );
      if (!_ownsProxySelection(groupName, intent)) return;
      _pendingSelectedRollback.remove(groupName);
      profilesAction.updateCurrentSelectedMap(groupName, rollbackName);
      dialogs.showBanner(
        currentAppLocalizations.changeProxyFailedTip,
        level: BannerLevel.error,
      );
      return;
    }
    if (!_ownsProxySelection(groupName, intent)) return;
    _pendingSelectedRollback.remove(groupName);
    if (!result.changed) {
      return;
    }
    try {
      if (ref.read(appSettingProvider).closeConnections) {
        await _core.closeConnections();
      } else {
        await _core.resetConnections();
      }
    } catch (error) {
      commonPrint.log(
        'changeProxy($groupName -> $proxyName) connection reset failed: $error',
        logLevel: coreFailureLogLevel(error),
      );
    }
    // After the reset, which closes the probes out through the tunnel too.
    if (_ownsProxySelection(groupName, intent)) {
      ref.read(routeTrackerProvider.notifier).markPicked();
    }
  }

  /// What a provider refresh or side-load started under: the profile, the
  /// Core's config epoch, and the provider's own kind and file. A config
  /// switched meanwhile may carry a provider of the same name; the late
  /// answer must not be written into it (#149).
  ({int? profileId, int coreEpoch, String type, String? path}) _providerScope(
    ExternalProvider provider,
  ) => (
    profileId: ref.read(currentProfileIdProvider),
    coreEpoch: ref.read(routeTrackerProvider).coreEpoch,
    type: provider.type,
    path: provider.path,
  );

  bool _stillScoped(
    ExternalProvider provider,
    ({int? profileId, int coreEpoch, String type, String? path}) scope,
  ) {
    if (!ref.mounted) return false;
    final current = ref
        .read(providersProvider)
        .where((item) => item.name == provider.name && item.type == scope.type)
        .firstOrNull;
    return current != null && scope == _providerScope(current);
  }

  /// False when nothing was written: the sync was refused, or the profile,
  /// the config or the provider changed while it ran.
  Future<bool> updateProvider(
    ExternalProvider provider, {
    bool showLoading = false,
  }) async {
    final operation = showLoading
        ? ref
              .read(updatingKeysProvider.notifier)
              .start(provider.updatingKey, scope: UpdatingScope.core)
        : null;
    final scope = _providerScope(provider);
    try {
      final clashProvidersAction = ref.read(
        clashProvidersActionProvider.notifier,
      );
      final ruleSet = await clashProvidersAction.remoteProviderOf(provider);
      if (!_stillScoped(provider, scope)) return false;
      if (ruleSet != null && !await clashProvidersAction.syncRemote(ruleSet)) {
        return false;
      }
      if (!_stillScoped(provider, scope)) return false;
      await _core.updateExternalProvider(provider.name, type: provider.type);
      final updated = await _core.getExternalProvider(
        provider.name,
        type: provider.type,
      );
      if (!_stillScoped(provider, scope)) return false;
      ref.read(providersProvider.notifier).setProvider(updated);
      return true;
    } finally {
      if (operation != null) {
        ref
            .read(updatingKeysProvider.notifier)
            .stop(provider.updatingKey, operation);
      }
    }
  }

  /// False when the profile, the config or the provider changed first: then
  /// neither the Core nor (see the caller) the file gets the old choice.
  Future<bool> sideLoadExternalProvider(
    ExternalProvider provider,
    String data, {
    bool showLoading = false,
  }) async {
    final operation = showLoading
        ? ref
              .read(updatingKeysProvider.notifier)
              .start(provider.updatingKey, scope: UpdatingScope.core)
        : null;
    final scope = _providerScope(provider);
    try {
      if (!_stillScoped(provider, scope)) return false;
      await _core.sideLoadExternalProvider(
        providerName: provider.name,
        type: provider.type,
        data: data,
      );
      final updated = await _core.getExternalProvider(
        provider.name,
        type: provider.type,
      );
      if (!_stillScoped(provider, scope)) return false;
      ref.read(providersProvider.notifier).setProvider(updated);
      return true;
    } finally {
      if (operation != null) {
        ref
            .read(updatingKeysProvider.notifier)
            .stop(provider.updatingKey, operation);
      }
    }
  }

  Future<void> addToLocalProxies(String proxyName) async {
    final appLocalizations = currentAppLocalizations;
    final definition = await _core.getProxyDefinition(proxyName);
    if (definition == null) {
      throw MessageException(
        appLocalizations.customIssueMissingProxies(proxyName),
      );
    }
    final (proxies, groupNames) = await (
      database.customProxiesDao.query().get(),
      database.proxyGroupsDao.names().get(),
    ).wait;
    final (:name, :added) = importProxy(
      definition,
      existing: [for (final proxy in proxies) proxy.definition],
      groupNames: groupNames.toSet(),
    );
    if (added == null) {
      dialogs.showBanner(appLocalizations.alreadyInLocalProxies(name));
      return;
    }
    final order = indexing.generateKeyBetween(
      proxies.map((proxy) => proxy.order).nonNulls.lastOrNull,
      null,
    );
    await database.customProxies.put(
      CustomProxy.fromDefinition(added).copyWith(order: order).toCompanion(),
    );
    dialogs.showBanner(appLocalizations.addedToLocalProxies(name));
  }

  Future<void> proxyDelayTest(Proxy proxy, [String? testUrl]) {
    return _runDelayTests([
      (proxies: [proxy], testUrl: testUrl),
    ]);
  }

  /// A [diagnostic] test times any answer and leaves the group health alone.
  Future<void> delayTest(
    List<Proxy> proxies, [
    String? testUrl,
    bool diagnostic = false,
  ]) async {
    await _runDelayTests([
      (proxies: proxies, testUrl: testUrl),
    ], diagnostic: diagnostic);
    ref.read(sortNumProvider.notifier).add();
  }

  Future<void> delayTestVisibleGroup(Group group) async {
    await _runDelayTests([
      (proxies: group.all, testUrl: group.testUrl),
    ], priority: ++_visibleGroupPriority);
    ref.read(sortNumProvider.notifier).add();
  }

  Future<void> delayTestGroups(List<Group> groups) async {
    await _runDelayTests([
      for (final group in groups) (proxies: group.all, testUrl: group.testUrl),
    ]);
    ref.read(sortNumProvider.notifier).add();
  }

  Future<void> delayTestPageGroup(
    String groupName, {
    bool matchSearch = true,
  }) async {
    final group = ref.read(groupsProvider).getGroup(groupName);
    if (group == null) {
      return;
    }
    final testing = ref.read(delayTestingGroupsProvider.notifier);
    if (!testing.start(groupName)) {
      return;
    }
    try {
      final query = SearchQuery(
        matchSearch ? ref.read(queryProvider(QueryTag.proxies)) : '',
      );
      await delayTest(
        group.all.whereMatches(query, (proxy) => proxy.searchFields).toList(),
        group.testUrl,
      );
    } finally {
      testing.stop(groupName);
    }
  }

  List<_DelayTestTarget> _resolveDelayTestTargets(
    List<_DelayTestBatch> batches,
  ) {
    final groups = ref.read(groupsProvider);
    final selectedMap = ref.read(
      currentProfileProvider.select((state) => state?.selectedMap ?? {}),
    );
    final seen = <String>{};
    final targets = <_DelayTestTarget>[];
    for (final batch in batches) {
      final fallbackTestUrl = ref.read(realTestUrlProvider(batch.testUrl));
      for (final proxy in batch.proxies) {
        final state = computeRealSelectedProxyState(
          proxy.name,
          groups: groups,
          selectedMap: selectedMap,
        );
        if (state.proxyName.isEmpty) {
          continue;
        }
        final currentTestUrl = state.testUrl.takeFirstValid([fallbackTestUrl]);
        final key = delayTestKey(currentTestUrl, state.proxyName);
        if (!seen.add(key)) {
          continue;
        }
        targets.add(
          _DelayTestTarget(
            proxyName: state.proxyName,
            testUrl: currentTestUrl,
            key: key,
          ),
        );
      }
    }
    return targets;
  }

  Future<void> _runDelayTests(
    List<_DelayTestBatch> batches, {
    bool diagnostic = false,
    int priority = 0,
  }) async {
    final targets = _resolveDelayTestTargets(batches);
    if (targets.isEmpty) {
      return;
    }
    final pending = ref.read(pendingDelayTestsProvider.notifier);
    final job = _DelayTestJob(
      targets,
      Duration(milliseconds: ref.read(appSettingProvider).delayTestTimeout),
      diagnostic: diagnostic,
    );
    _delayTestJobs.add(job);
    // TaskPool.run starts a task synchronously while it has an idle slot.
    job.startedOnDispatch.addAll(
      targets.take(_delayTestPool.idleSlots).map((target) => target.key),
    );
    pending.apply(acquired: job.held, started: job.startedOnDispatch);
    try {
      await Future.wait(
        targets.map(
          (target) => _delayTestPool.run(
            () => _runDelayTest(job, target),
            priority: priority,
          ),
        ),
      );
    } finally {
      _delayTestJobs.remove(job);
      _flushDelayResults();
      final abandoned = job.held.toList();
      job.held.clear();
      pending.apply(
        finished: abandoned.where(job.startedOnDispatch.contains),
        released: abandoned.where(
          (key) => !job.startedOnDispatch.contains(key),
        ),
      );
    }
  }

  Future<void> _runDelayTest(_DelayTestJob job, _DelayTestTarget target) async {
    if (job.cancelled || job.retired.contains(target.key)) {
      return;
    }
    if (!job.startedOnDispatch.contains(target.key)) {
      _bufferedStarts.add(target.key);
      _scheduleDelayFlush();
    }
    try {
      final delay = await _core.testDelay(
        TestDelayParams(
          proxyName: target.proxyName,
          testUrl: target.testUrl,
          timeout: job.timeout.inMilliseconds,
          diagnostic: job.diagnostic,
        ),
      );
      if (!job.cancelled && !job.retired.contains(target.key)) {
        _bufferDelay(delay);
      }
    } catch (error) {
      if (error is CoreMethodException && error.isCoreUnavailable) {
        job.cancelled = true;
      }
      commonPrint.log(
        'Delay test failed for ${target.proxyName}: $error',
        logLevel: coreFailureLogLevel(error),
      );
    } finally {
      job.retired.remove(target.key);
      if (job.held.remove(target.key)) {
        _bufferedFinishes.add(target.key);
        _scheduleDelayFlush();
      }
    }
  }
}
