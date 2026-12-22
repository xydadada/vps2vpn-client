part of '../action.dart';

enum _SetupTaskResult { completed, handoffToCoreRestart, failed }

typedef _SetupInputs = (
  SetupState,
  PatchClashConfig,
  NetworkProps,
  SetupParams,
);

typedef _ProfileVersion = (int?, String?, DateTime?);

typedef BuiltProfile = ({
  String yaml,
  String md5,
  ConfigCounts counts,
  SetupBase? base,
});

class _RunRequest {
  final bool running;
  final bool initialize;

  /// Adopts a run the Android service has, config and groups alike.
  final bool resume;
  final DateTime? previousStartTime;

  const _RunRequest({
    required this.running,
    required this.initialize,
    required this.resume,
    required this.previousStartTime,
  });
}

@Riverpod(keepAlive: true)
class SetupAction extends _$SetupAction {
  CoreController get _core => ref.read(coreHandlerProvider);

  Timer? _runtimeTimer;
  final _setupScheduler = SerialTaskScheduler();

  bool get _advancedMode =>
      ref.read(appSettingProvider).advancedMode || vps2vpnUpstreamUi;
  final _listenerScheduler = SerialTaskScheduler();
  _RunRequest? _latestRunRequest;
  DateTime? _startTime;
  var _resumeOnRestart = false;
  ({String digest, Set<String> names})? _outboundNames;
  _SetupInputs? _appliedInputs;
  _ProfileVersion? _appliedProfile;
  // While the Core is replacing a graph, a delayed health event can ask for
  // groups independently of setup. Only a confirmed graph can be relabelled.
  bool _groupsPending = false;

  bool get _canReadGroups =>
      !_groupsPending &&
      (_appliedProfile == null ||
          _matchesProfile(_appliedProfile, ref.read(currentProfileProvider)));

  // Why the selected profile could not be prepared or applied.
  String? _rejectedReason;
  var _lastPushDuration = Duration.zero;
  var _pendingForceApply = false;
  // The mode the Core runs, from the last config push or update.
  Mode? _coreMode;

  bool get _isRunning => _startTime != null && _startTime!.isBeforeNow;

  @override
  void build() {
    ref.onDispose(_stopRuntimeTicker);
    ref.listen(appVisibleProvider, (_, _) => _syncRuntimeTicker());
    ref.listen(
      appSettingProvider.select((state) => state.showTrayTitle),
      (_, _) => _syncRuntimeTicker(),
    );
  }

  bool get _isTrafficShown =>
      ref.read(appVisibleProvider) ||
      (system.isMacOS &&
          !ref.read(safeModeProvider) &&
          ref.read(appSettingProvider).showTrayTitle);

  SetupParams get _setupParams => SetupParams(
    selectedMap: ref.read(selectedMapProvider),
    options: ref.read(coreOptionsProvider),
  );

  // The selection reaches the Core through changeProxy, not through an apply.
  SetupParams get _appliedParams =>
      _setupParams.copyWith(selectedMap: const {});

  Future<bool> fullSetup() async {
    if (!ref.read(initProvider)) return true;
    ref.read(proxiesActionProvider.notifier).cancelDelayTests();
    ref.read(delayDataSourceProvider.notifier).clear();
    final setupResult = applyProfile(force: true);
    ref.read(logsProvider.notifier).value = FixedList(maxLogsLength);
    ref.read(requestsProvider.notifier).value = FixedList(maxRequestsLength);
    ref.read(dnsQueriesProvider.notifier).value = FixedList(
      maxDnsQueriesLength,
    );
    ref.read(dnsQueryCountProvider.notifier).value = 0;
    ref.read(requestCountProvider.notifier).value = 0;
    try {
      return await setupResult;
    } catch (e, s) {
      commonPrint.log('fullSetup ===> ${compactError(e)}, $s');
      return false;
    }
  }

  void _setLocalRunning(bool running) {
    _stopRuntimeTicker();
    if (!running) {
      _startTime = null;
      debouncer.cancel(FunctionTag.applyProfile);
      _pendingForceApply = false;
      _updateRunTime();
      return;
    }

    _startTime ??= DateTime.now();
    _updateRunTime();
    _syncRuntimeTicker();
  }

  void _syncRuntimeTicker() {
    if (_startTime == null || !_isTrafficShown) {
      _stopRuntimeTicker();
      return;
    }
    if (_runtimeTimer != null) {
      return;
    }
    _refreshRunningState();
    _runtimeTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshRunningState(),
    );
  }

  void _stopRuntimeTicker() {
    _runtimeTimer?.cancel();
    _runtimeTimer = null;
  }

  void _refreshRunningState() {
    _updateRunTime();
    unawaited(ref.read(commonActionProvider.notifier).updateTraffic());
  }

  void _updateRunTime() {
    final startTime = _startTime;
    ref.read(runTimeProvider.notifier).value = startTime == null
        ? null
        : DateTime.now().millisecondsSinceEpoch -
              startTime.millisecondsSinceEpoch;
  }

  @protected
  Future<DateTime?> serviceStartTime() async => service?.getRunTime();

  Future<void> initStatus() async {
    if (!globalState.needInitStatus) {
      return;
    }
    _startTime = await serviceStartTime();
    if (_isRunning) {
      globalState.lastConfigMd5 = await preferences.getAppliedConfigMd5();
      await _start(_beginRun(true, initialize: true, resume: true));
    } else if (ref.read(appSettingProvider).autoRun) {
      await setRunning(true, initialize: true);
    } else {
      await globalState.safeRun(() => applyProfile(force: true));
    }
  }

  bool get wantsRunning => ref.read(isStartProvider) || _resumeOnRestart;

  /// The lost session gets no stop; work begun for the old run stops counting.
  void onCoreLost() {
    vpsCancelTakeover();
    if (_startTime == null) {
      return;
    }
    _resumeOnRestart = true;
    _latestRunRequest = null;
    _setLocalRunning(false);
    ref.read(runningVpnOptionsProvider.notifier).value = null;
  }

  void resumeOnRestart() {
    _resumeOnRestart = true;
  }

  Future<bool> setRunning(bool running, {bool initialize = false}) {
    if (running && !initialize && !ref.read(initProvider)) {
      return Future.value(true);
    }
    final request = _beginRun(running, initialize: running && initialize);
    return running ? _start(request) : _stop(request);
  }

  _RunRequest _beginRun(
    bool running, {
    required bool initialize,
    bool resume = false,
  }) {
    final request = _RunRequest(
      running: running,
      initialize: initialize,
      resume: resume,
      previousStartTime: _startTime,
    );
    _latestRunRequest = request;
    _resumeOnRestart = false;
    _setLocalRunning(running);
    if (request.initialize) {
      globalState.needInitStatus = false;
    }
    return request;
  }

  Future<bool> _start(_RunRequest request) async {
    // vps2vpn: close other proxy apps, move off a taken port, clear a stale
    // system proxy. A resume after a core restart is our own run continuing.
    final portBefore = ref.read(patchClashConfigProvider).mixedPort;
    if (!request.resume) {
      await globalState.safeRun(() => vpsBeforeConnect(ref), silence: true);
      if (!_isCurrent(request)) {
        return false;
      }
    } else {
      vpsEnsureGuard(ref);
    }
    if (request.initialize) {
      var applied = false;
      try {
        applied = await applyProfile(
          force: !request.resume,
          preloadInvoke: () => _startCoreRunning(request),
        );
      } catch (error) {
        if (_isCurrent(request)) {
          dialogs.showBanner(
            userFacingErrorMessage(error, currentAppLocalizations),
            level: BannerLevel.error,
          );
        }
      }
      if (!applied && _isCurrent(request)) {
        await globalState.safeRun(() => setRunning(false));
      }
      return applied;
    }

    final selected = ref.read(currentProfileIdProvider);
    final needsProfile =
        selected != null &&
        !_matchesProfile(_appliedProfile, ref.read(currentProfileProvider));
    if (_rejectedReason != null || needsProfile) {
      try {
        final applied = await applyProfile(force: true);
        if (!_isCurrent(request)) return false;
        if (!applied) {
          if (_rejectedReason case final reason?) {
            throw MessageException(reason);
          }
          _rollbackRunning(request);
          return false;
        }
      } catch (_) {
        _rollbackRunning(request);
        rethrow;
      }
    }

    if (ref.read(patchClashConfigProvider).mixedPort != portBefore) {
      await updateConfig();
      if (!_isCurrent(request)) {
        return false;
      }
    }

    try {
      await _startCoreRunning(request);
    } catch (_) {
      _rollbackRunning(request);
      rethrow;
    }
    final applied = await inputsApplied();
    if (_isCurrent(request) && !applied) {
      applyProfileDebounce(force: true, silence: true);
    }
    return true;
  }

  Future<void> _startCoreRunning(_RunRequest request) async {
    try {
      await _setCoreRunning(request);
    } catch (error) {
      if (_isCurrent(request) || !_isUnanswered(error)) {
        rethrow;
      }
    }
  }

  Future<bool> _stop(_RunRequest request) async {
    vpsCancelTakeover();
    vpsForgetForeignProxy();
    (Object, StackTrace)? unanswered;
    try {
      await _setCoreRunning(request);
    } catch (error, stackTrace) {
      if (!_isUnanswered(error)) {
        _rollbackRunning(request);
        rethrow;
      }
      unanswered = (error, stackTrace);
    }
    if (!_isCurrent(request)) {
      return true;
    }
    resetCoreTraffic();
    ref.read(trafficsProvider.notifier).clear();
    ref.read(totalTrafficProvider.notifier).value = const Traffic();
    // A silent Core is gone or hung; running again would proxy traffic to it.
    if (unanswered case (final error, final stackTrace)) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    return true;
  }

  Future<void> _setCoreRunning(_RunRequest request) {
    return _listenerScheduler.run(() async {
      if (!_isCurrent(request) ||
          request.running && ref.read(suspendProvider) ||
          ref.read(safeModeProvider)) {
        return;
      }
      await _setListening(request.running);
    });
  }

  @protected
  bool get usesAndroidVpn => system.isAndroid;

  Future<VpnOptions?> _listenerOptions() async {
    try {
      return await ref.read(vpnOptionsProvider.future);
    } on InvalidVpnRoutes {
      // The desktop listener never consumes Android's route list.
      if (usesAndroidVpn) rethrow;
      return null;
    }
  }

  Future<void> _setListening(bool running) async {
    // Stopping a working tunnel must not depend on the next configuration.
    final vpnOptions = running ? await _listenerOptions() : null;
    try {
      await setCoreRunning(running);
    } catch (error) {
      if (_isUnanswered(error)) {
        ref.read(runningVpnOptionsProvider.notifier).value = null;
      }
      rethrow;
    }
    ref.read(runningVpnOptionsProvider.notifier).value = vpnOptions;
  }

  bool _isUnanswered(Object error) =>
      isUnansweredCoreError(error) ||
      error is CoreMethodException && error.code == 'service_refused';

  /// An excluded SSID parks the listener without ending the run.
  void syncSuspend() {
    debouncer.call(FunctionTag.suspend, () {
      return _listenerScheduler.run(() async {
        if (!ref.read(isStartProvider) || ref.read(safeModeProvider)) {
          return;
        }
        try {
          await _setListening(!ref.read(suspendProvider));
        } on InvalidVpnRoutes catch (error) {
          dialogs.showBanner(error.message, level: BannerLevel.error);
        } catch (error) {
          if (!_isUnanswered(error)) {
            rethrow;
          }
        }
      });
    });
  }

  Future<void> restartVpn() async {
    if (!ref.read(isStartProvider)) {
      return;
    }
    final before = _latestRunRequest;
    try {
      await _listenerOptions();
    } on InvalidVpnRoutes catch (error) {
      dialogs.showBanner(error.message, level: BannerLevel.error);
      return;
    }
    if (!ref.mounted ||
        !identical(_latestRunRequest, before) ||
        !ref.read(isStartProvider)) {
      return;
    }
    final request = _beginRun(false, initialize: false);
    if (await _stop(request) && ref.mounted && _isCurrent(request)) {
      await setRunning(true);
    }
  }

  void _rollbackRunning(_RunRequest request) {
    if (!_isCurrent(request)) {
      return;
    }
    _startTime = request.previousStartTime;
    _setLocalRunning(!request.running);
  }

  bool _isCurrent(_RunRequest request) => identical(_latestRunRequest, request);

  Future<void> updateConfigDebounce() async {
    debouncer.call(FunctionTag.updateConfig, updateConfig);
  }

  @protected
  Future<void> setCoreRunning(bool running) {
    return running ? _core.startListener() : _core.stopListener();
  }

  @protected
  void resetCoreTraffic() {
    _core.resetTraffic();
  }

  @visibleForTesting
  Future<void> updateConfig() async {
    await globalState.safeRun(() async {
      final patchConfig = ref.read(patchClashConfigProvider);
      final shouldContinueSetup = await requestAdmin(patchConfig.tun.enable);
      if (!shouldContinueSetup) {
        await _restartCoreAfterAuthorization();
        return;
      }
      // The UAC prompt can wait on the user; send what is set now, not what
      // was set when it opened.
      final latest = ref.read(patchClashConfigProvider);
      final networkSetting = ref.read(networkSettingProvider);
      final params = _effectivePatchConfig(latest).toUpdateParams(
        authentication: networkSetting.authentication.credentials,
        options: ref.read(coreOptionsProvider),
      );
      await _core.updateConfig(params);
      await coreModeApplied(params.mode);
    });
  }

  /// Connections opened under the mode the Core just left keep that mode's
  /// exit, so a switch to Direct would leave them on the proxy (FlClash
  /// #2944). They go as on a proxy change: closed, or with the setting off,
  /// only reset.
  @visibleForTesting
  Future<void> coreModeApplied(Mode mode) async {
    final previous = _coreMode;
    _coreMode = mode;
    if (previous == null || previous == mode) return;
    try {
      if (ref.read(appSettingProvider).closeConnections) {
        await _core.closeConnections();
      } else {
        await _core.resetConnections();
      }
    } catch (error) {
      commonPrint.log(
        'mode change ($previous -> $mode) connection reset failed: $error',
        logLevel: coreFailureLogLevel(error),
      );
    }
  }

  @protected
  Duration get minApplyDebounce => const Duration(seconds: 2);

  /// A push held up by a rule-set download or a Core timeout says little
  /// about the load, yet would hold back every apply after it.
  @protected
  Duration get maxApplyDebounce => const Duration(seconds: 10);

  void applyProfileDebounce({bool silence = false, bool force = false}) {
    _pendingForceApply |= force;
    debouncer.call(
      FunctionTag.applyProfile,
      (silence) {
        final force = _pendingForceApply;
        _pendingForceApply = false;
        applyProfile(silence: silence, force: force);
      },
      args: [silence],
      duration: Duration(
        microseconds: _lastPushDuration.inMicroseconds.clamp(
          minApplyDebounce.inMicroseconds,
          maxApplyDebounce.inMicroseconds,
        ),
      ),
    );
  }

  /// Simple mode offers smart routing and proxy-all only. A direct-mode
  /// hotkey set up in advanced mode would otherwise leave it "connected"
  /// while routing nothing, with the tray ticking "Rule mode".
  void changeMode(Mode mode) {
    if (!visibleModes(_advancedMode).contains(mode)) mode = Mode.rule;
    ref
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mode: mode));
    if (mode == Mode.global) {
      ref.read(proxiesActionProvider.notifier)
        ..updateCurrentGroupName(GroupName.GLOBAL.name)
        ..ensureGlobalOutbound();
    }
  }

  /// For leaving an editor: a profile whose inputs match the config the Core
  /// already runs is not rebuilt, which on a large profile takes a while.
  void autoApplyProfile() {
    runAfterFrame(() async {
      if (!await inputsApplied()) {
        await applyProfile();
      }
    });
  }

  void applyIfGlobalRulesUsed() {
    final profile = ref.read(currentProfileProvider);
    if (profile == null || profile.type == ProfileType.custom) {
      return;
    }
    applyProfileDebounce(silence: true);
  }

  /// Whether the Core runs what the current profile and settings make now.
  Future<bool> inputsApplied() async {
    final applied = _appliedInputs;
    if (applied == null) {
      return false;
    }
    final profileId = ref.read(currentProfileIdProvider);
    final SetupState setupState;
    try {
      setupState = await ref.read(setupStateProvider(profileId).future);
    } catch (_) {
      return false;
    }
    return applied ==
        (
          setupState,
          _effectivePatchConfig(ref.read(patchClashConfigProvider)),
          ref.read(networkSettingProvider),
          _appliedParams,
        );
  }

  // A failed build keeps the previous Core config; authorization errors throw.
  Future<bool> applyProfile({
    bool silence = false,
    bool force = false,
    Future<void> Function()? preloadInvoke,
  }) async {
    final result = await _runSetup(
      force: force,
      silence: silence,
      preloadInvoke: preloadInvoke,
    );
    if (result != _SetupTaskResult.failed) {
      vpsStartupMark('config-applied');
    }
    return result != _SetupTaskResult.failed;
  }

  Future<_SetupTaskResult> _runSetup({
    bool silence = false,
    bool force = false,
    Future<void> Function()? preloadInvoke,
  }) async {
    final result = await _setupScheduler.run(() {
      return _setupConfig(
        force: force,
        silence: silence,
        preloadInvoke: preloadInvoke,
      );
    });
    if (result != _SetupTaskResult.handoffToCoreRestart) {
      return result;
    }
    // Release the current serial task before restartCore reapplies the profile.
    final restarted = await _restartCoreAfterAuthorization();
    return restarted ? _SetupTaskResult.completed : _SetupTaskResult.failed;
  }

  Future<bool> _restartCoreAfterAuthorization() async {
    try {
      return await ref.read(coreActionProvider.notifier).restartCore();
    } catch (_) {
      ref.read(authorizedTunEnableProvider.notifier).value =
          TunAuthorizationState.none;
      rethrow;
    }
  }

  /// With a base, [BuiltProfile.yaml] is only the overlay the Core applies.
  Future<BuiltProfile> getProfile({
    required SetupState setupState,
    required PatchClashConfig patchConfig,
  }) async {
    final profileId = setupState.profileId;
    if (profileId == null) {
      final yaml = await encodeYamlTask(
        inboundConfigOf(
          patchConfig,
          authentication: ref
              .read(networkSettingProvider)
              .authentication
              .credentials,
        ),
      );
      return (
        yaml: yaml,
        md5: yaml.toMd5(),
        counts: configCountsOf(const {}),
        base: null,
      );
    }
    final defaultUA = globalState.packageInfo.ua;
    final networkSetting = ref.read(
      networkSettingProvider.select(
        (state) => (
          appendSystemDns: state.appendSystemDns,
          bypassPrivateRoute: state.bypassPrivateRoute,
          authentication: state.authentication,
        ),
      ),
    );
    final appendSystemDns = networkSetting.appendSystemDns;
    final isCustom = setupState.profileType == ProfileType.custom;
    final scriptContent = isCustom ? null : await setupState.script?.content;
    final hasScript = scriptContent?.isNotEmpty == true;
    final profileBase = !isCustom && !hasScript
        ? await _core.getProfileBase(profileId)
        : null;
    Map<String, dynamic> rawConfig = isCustom
        ? {
            'proxies': appProxiesPayload(
              setupState.appProxies,
              dialers: setupState.proxyDialers,
              groups: setupState.proxyGroups,
            ),
          }
        : profileBase?.base.config ?? await _core.readConfig(profileId);
    final proxyGroups = isCustom ? setupState.proxyGroups : <ProxyGroup>[];
    final rules = isCustom ? setupState.rules : <Rule>[];
    if (hasScript) {
      rawConfig = await handleEvaluate(scriptContent!, rawConfig);
    }
    final directory = await appPath.profilesPath;
    final hasCustomExit =
        setupState.addedRules.any((rule) => rule.customExit) ||
        setupState.mitmModules.isNotEmpty;
    final injected = await _resolveInjectedProviders(
      setupState,
      proxyGroups: proxyGroups,
      rules: rules,
    );
    final res = await makeRealProfileTask(
      MakeRealProfileState(
        rules: rules,
        proxyGroups: proxyGroups,
        injectedProxyProviders: injected.proxies,
        injectedRuleProviders: injected.rules,
        profilesPath: directory,
        profileId: profileId,
        rawConfig: rawConfig,
        realPatchConfig: patchConfig,
        overrides: setupState.overrides,
        bypassPrivateRoute: networkSetting.bypassPrivateRoute,
        appendSystemDns: appendSystemDns,
        // sing-tun points the system resolver at the TUN by default with
        // auto-route everywhere but macOS, where native does it through a
        // dynamic store entry that configd drops when the Core exits.
        defaultTunDnsMode: system.isMacOS ? 'native' : null,
        addedRules: setupState.addedRules,
        defaultUA: defaultUA,
        authentication: networkSetting.authentication.credentials,
        exitTargets: setupState.exitTargets,
        outboundNames: profileBase != null && hasCustomExit
            ? await _outboundNamesOf(profileId, profileBase.base.digest)
            : null,
        defaultExitTarget: profileBase == null
            ? null
            : lastMatchTarget(profileBase.base.matchRules) ??
                  profileBase.base.mainSelector,
        safeMode: ref.read(safeModeProvider),
        mitmModules: setupState.mitmModules,
      ),
    );
    if (profileBase == null) {
      return (yaml: res.yaml, md5: res.md5, counts: res.counts, base: null);
    }
    final (:base, :path) = profileBase;
    return (
      yaml: res.yaml,
      md5: '${res.md5}${base.digest}'.toMd5(),
      counts: (
        groups: res.counts.groups + base.proxyGroups,
        proxies: res.counts.proxies + base.proxies,
        rules: res.counts.rules + base.rules,
      ),
      base: SetupBase(path: path, overlay: res.yaml, digest: base.digest),
    );
  }

  Future<Set<String>> _outboundNamesOf(int profileId, String digest) async {
    final cached = _outboundNames;
    if (cached != null && cached.digest == digest) {
      return cached.names;
    }
    final outbounds = await _core.getProfileOutbounds(profileId);
    // Do not cache the new file's names under the previous file's digest.
    // Older Cores return only the two lists.
    if (outbounds['digest'] case final String actual when actual != digest) {
      throw const CoreMethodException(
        code: 'profile_changed',
        message: 'profile changed while preparing configuration',
      );
    }
    final names = outboundNamesOf(outbounds);
    _outboundNames = (digest: digest, names: names);
    return names;
  }

  /// Only what the custom profile actually references is injected, so an
  /// app-level provider costs nothing in the profiles that never name it.
  Future<({Map<String, dynamic> proxies, Map<String, dynamic> rules})>
  _resolveInjectedProviders(
    SetupState setupState, {
    required List<ProxyGroup> proxyGroups,
    required List<Rule> rules,
  }) async {
    final usedProxyProviders = <String>{
      for (final proxyGroup in proxyGroups) ...?proxyGroup.use,
    };
    final usedRuleProviders = <String>{
      for (final rule in rules) ...rule.ruleSets,
      if (setupState.profileType == ProfileType.custom)
        ...setupState.overrides.ruleSets,
    };
    if (usedProxyProviders.isEmpty && usedRuleProviders.isEmpty) {
      return (
        proxies: const <String, dynamic>{},
        rules: const <String, dynamic>{},
      );
    }
    final options = setupState.overrides.proxyProviders;
    final proxies = <String, dynamic>{};
    for (final entry in setupState.profileProviders.entries) {
      if (!usedProxyProviders.contains(entry.key)) {
        continue;
      }
      proxies[entry.key] = {
        'type': 'file',
        'path': await appPath.getProfilePath(entry.value.toString()),
        ...?options[entry.key]?.definition,
      };
    }
    final clashProvidersAction = ref.read(
      clashProvidersActionProvider.notifier,
    );
    final ruleProviders = <String, dynamic>{};
    for (final provider in setupState.clashProviders) {
      if (!usedRuleProviders.contains(provider.label)) {
        continue;
      }
      final prepared = await clashProvidersAction.prepare(provider);
      ruleProviders[prepared.label] = prepared.definition(
        await prepared.corePath,
      );
    }
    return (proxies: proxies, rules: ruleProviders);
  }

  Future<String> getProfileWithId(int profileId) async {
    Future<String> preview() async {
      final setupState = await ref.read(setupStateProvider(profileId).future);
      final res = await getProfile(
        setupState: setupState,
        patchConfig: ref.read(patchClashConfigProvider),
      );
      return switch (res.base) {
        final base? => await _core.buildProfile(base),
        null => res.yaml,
      };
    }

    try {
      try {
        return await preview();
      } on CoreMethodException catch (error) {
        if (error.code != 'profile_changed' || !ref.mounted) rethrow;
        return await preview();
      }
    } catch (e) {
      dialogs.showBanner(
        userFacingErrorMessage(e, currentAppLocalizations),
        level: BannerLevel.error,
      );
    }
    return '';
  }

  PatchClashConfig _effectivePatchConfig(PatchClashConfig patchConfig) {
    if (ref.read(safeModeProvider)) {
      return patchConfig.copyWith(
        tun: patchConfig.tun.copyWith(enable: false),
        externalController: ExternalControllerStatus.close,
      );
    }
    final authorized =
        ref.read(authorizedTunEnableProvider) ==
        TunAuthorizationState.authorized;
    return patchConfig.copyWith(
      tun: patchConfig.tun.copyWith(
        enable: patchConfig.tun.enable && authorized,
      ),
      externalController: patchConfig.secret.isEmpty
          ? ExternalControllerStatus.close
          : patchConfig.externalController,
    );
  }

  @protected
  Future<AuthorizeCode> authorizeCore() {
    return system.authorizeCore();
  }

  @visibleForTesting
  Future<bool> requestAdmin(bool enableTun) async {
    if (!enableTun || ref.read(safeModeProvider)) {
      return true;
    }
    final authorizationState = ref.read(authorizedTunEnableProvider);
    if (authorizationState != TunAuthorizationState.none) {
      return true;
    }

    final authorizationNotifier = ref.read(
      authorizedTunEnableProvider.notifier,
    );
    authorizationNotifier.value = TunAuthorizationState.unauthorized;

    final AuthorizeCode code;
    try {
      code = await authorizeCore();
    } catch (_) {
      authorizationNotifier.value = TunAuthorizationState.none;
      rethrow;
    }

    switch (code) {
      case AuthorizeCode.success:
        authorizationNotifier.value = TunAuthorizationState.authorized;
        return false;
      case AuthorizeCode.none:
        authorizationNotifier.value = TunAuthorizationState.authorized;
        return true;
      case AuthorizeCode.error:
        authorizationNotifier.value = TunAuthorizationState.none;
        ref
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith.tun(enable: false));
        // vps2vpn simple mode switches the system proxy off when it turns TUN
        // on (one takeover at a time). Without TUN, put the proxy back, or the
        // app shows "connected" while nothing goes through it.
        if (!ref.read(appSettingProvider).advancedMode && !vps2vpnUpstreamUi) {
          ref
              .read(networkSettingProvider.notifier)
              .update((s) => s.copyWith(systemProxy: true));
        }
        dialogs.showBanner(
          currentAppLocalizations.tunAuthorizationFailed,
          level: BannerLevel.error,
        );
        return true;
    }
  }

  /// An empty profile list is left alone: it is the first-run state, and it is
  /// what the profile stream holds before its first emission.
  @visibleForTesting
  Profile? recoverMissingProfile() {
    final profileId = ref.read(currentProfileIdProvider);
    if (profileId == null) return null;
    final profiles = ref.read(profilesProvider);
    if (profiles.isEmpty) return null;
    final fallback = profiles.first;
    commonPrint.log(
      'profile $profileId is missing, falling back to ${fallback.id}',
      logLevel: LogLevel.warning,
    );
    ref.read(currentProfileIdProvider.notifier).value = fallback.id;
    return fallback;
  }

  bool _matchesProfile(_ProfileVersion? built, Profile? current) {
    if (built == null || built.$1 != current?.id || built.$2 != current?.url) {
      return false;
    }
    final updated = current?.lastUpdateDate;
    final original = built.$3;
    if (original == updated) return true;
    // Drift reads the optimistic timestamp back at whole-second precision.
    if (original == null || updated == null) return false;
    const second = Duration.microsecondsPerSecond;
    final persisted = original.microsecondsSinceEpoch ~/ second * second;
    return persisted == updated.microsecondsSinceEpoch;
  }

  Future<_SetupTaskResult> _setupConfig({
    bool force = false,
    bool silence = false,
    bool retryProfileChange = true,
    Future<void> Function()? preloadInvoke,
  }) async {
    var profile = ref.read(currentProfileProvider) ?? recoverMissingProfile();
    final missing = profile;
    final selectedId = ref.read(currentProfileIdProvider);
    bool stillSelected() {
      if (!ref.mounted || ref.read(currentProfileIdProvider) != selectedId) {
        return false;
      }
      final current = ref.read(currentProfileProvider);
      return current?.id == missing?.id &&
          current?.type == missing?.type &&
          current?.url == missing?.url &&
          current?.ageSecretKey == missing?.ageSecretKey;
    }

    // Rebuild once within this scheduler slot. Listener startup runs in
    // parallel with config.setup, so retain its result across the retry.
    Future<void>? preload;
    Future<void> preloadOnce() => preload ??= preloadInvoke!();
    Future<_SetupTaskResult> retry() async {
      if (!stillSelected()) return _SetupTaskResult.failed;
      return _setupConfig(
        force: true,
        silence: silence,
        retryProfileChange: false,
        preloadInvoke: preloadInvoke == null ? null : preloadOnce,
      );
    }

    if (missing != null) {
      final ready = await globalState.safeRun(() async {
        try {
          await ref
              .read(profilesActionProvider.notifier)
              .downloadMissingProfile(missing);
          return true;
        } catch (error) {
          if (stillSelected() && missing.type == ProfileType.url) {
            _rejectedReason = userFacingErrorMessage(
              error,
              currentAppLocalizations,
            );
          }
          rethrow;
        }
      });
      if (ready != true) return _SetupTaskResult.failed;
    }
    if (!stillSelected()) return _SetupTaskResult.failed;
    final requestedTun = ref.read(patchClashConfigProvider).tun.enable;
    final shouldContinueSetup = await requestAdmin(requestedTun);
    if (!shouldContinueSetup) {
      return _SetupTaskResult.handoffToCoreRestart;
    }
    if (!stillSelected()) return _SetupTaskResult.failed;
    profile = ref.read(currentProfileProvider);
    final version = (profile?.id, profile?.url, profile?.lastUpdateDate);
    bool currentBuild() =>
        stillSelected() &&
        _matchesProfile(version, ref.read(currentProfileProvider));
    Future<void> refreshGroups() async {
      if (!currentBuild()) return;
      await ref.read(proxiesActionProvider.notifier).updateGroups();
      if (!currentBuild()) return;
      final providers = await _core.getExternalProviders();
      if (currentBuild()) {
        ref.read(providersProvider.notifier).value = providers;
      }
    }

    final patchConfig = ref.read(patchClashConfigProvider);
    if (patchConfig.tun.enable && !requestedTun) {
      return _SetupTaskResult.failed;
    }
    commonPrint.log('setup ===> ${profile?.realLabel}');
    final pushWatch = Stopwatch()..start();
    final realPatchConfig = _effectivePatchConfig(patchConfig);
    final networkSetting = ref.read(networkSettingProvider);
    SetupState? setupState;
    var changed = false;
    final realProfile = await globalState.safeRun<BuiltProfile?>(() async {
      try {
        final state = await ref.read(setupStateProvider(profile?.id).future);
        setupState = state;
        return await getProfile(
          setupState: state,
          patchConfig: realPatchConfig,
        );
      } catch (error) {
        if (error is CoreMethodException &&
            error.code == 'profile_changed' &&
            retryProfileChange) {
          changed = true;
          return null;
        }
        if (!currentBuild()) return null;
        _rejectedReason = userFacingErrorMessage(
          error,
          currentAppLocalizations,
        );
        rethrow;
      }
    }, title: 'build profile');
    if (changed) return retry();
    if (!currentBuild()) return _SetupTaskResult.failed;
    final profileFailed = realProfile == null;
    if (profileFailed) {
      // Pushing the empty YAML would be accepted as a valid config with no
      // proxies, so an active TUN would send everything DIRECT. Keep running
      // whatever was applied last; safeRun has already shown the error.
      return _SetupTaskResult.failed;
    }
    final setupParams = _setupParams.copyWith(base: realProfile.base);
    final inputs = switch (setupState) {
      final state? when !profileFailed => (
        state,
        realPatchConfig,
        networkSetting,
        _appliedParams,
      ),
      _ => null,
    };
    final yamlString = realProfile.yaml;
    final yamlMd5 = realProfile.md5;
    if (!profileFailed && yamlMd5 == globalState.lastConfigMd5 && !force) {
      final needsSnapshot = _groupsPending;
      _appliedInputs = inputs;
      _appliedProfile = version;
      _groupsPending = false;
      _rejectedReason = null;
      final groups = ref.read(groupsProvider);
      final owner = groupProfileKey(ref.read(currentProfileProvider));
      if (!needsSnapshot &&
          groups is ProfileGroups &&
          groups.profile != owner) {
        ref.read(groupsProvider.notifier).value = ProfileGroups(
          owner,
          List.of(groups),
        );
      }
      globalState.lastConfigCounts = realProfile.counts;
      await preloadInvoke?.call();
      if (needsSnapshot && currentBuild()) {
        await globalState.safeRun(refreshGroups, silence: true);
      }
      return currentBuild()
          ? _SetupTaskResult.completed
          : _SetupTaskResult.failed;
    }
    // Do not publish the new inputs until the Core accepts the complete file.
    _appliedInputs = null;
    _appliedProfile = null;
    _groupsPending = true;
    globalState.lastConfigMd5 = null;
    globalState.lastConfigCounts = null;
    if (system.isAndroid) {
      await ref.read(vpnOptionsProvider.future);
      await preferences.saveShareState(ref.read(sharedStateProvider));
      await preferences.saveAppliedConfigMd5(null);
    }
    // Recaptured so _start's catch can roll back after safeRun swallows it.
    (Object, StackTrace)? handoffFailure;
    var setupFailed = false;
    await globalState.loadingRun(
      () async {
        try {
          if (setupParams.base == null) {
            final configFilePath = await appPath.configFilePath;
            await File(configFilePath).writeAsStringAtomically(yamlString);
          }
          final profileId = profile?.id;
          if (profileId != null) {
            // A Core that ran elevated may have left these root-owned; it
            // reclaims them once it runs elevated again, so the config goes on.
            try {
              await appPath.ensureProviderDirs(profileId);
            } on FileSystemException catch (error) {
              commonPrint.log(
                'provider directories unavailable: ${compactError(error)}',
                logLevel: LogLevel.warning,
              );
            }
          }
          try {
            if (!currentBuild()) {
              setupFailed = true;
              return;
            }
            await _core.setupConfig(
              params: setupParams,
              preloadInvoke: preloadInvoke == null ? null : preloadOnce,
            );
          } on CoreMethodException catch (error) {
            if (error.code == 'profile_changed' && retryProfileChange) {
              changed = true;
              return;
            }
            if (!currentBuild()) {
              setupFailed = true;
              return;
            }
            if (error.code != 'config_rejected') {
              rethrow;
            }
            // On replacement the Core keeps the previous profile's graph.
            // Never relabel it as this profile, even on a later health event.
            _rejectedReason = error.message;
            globalState.lastConfigCounts = configCountsOf(const {});
            ref.read(groupsProvider.notifier).value = ProfileGroups(
              groupProfileKey(profile),
              const [],
            );
            ref.read(providersProvider.notifier).value = const [];
            throw MessageException(error.message);
          }
        } catch (e, s) {
          setupFailed = true;
          if (!currentBuild()) return;
          _rejectedReason = e is MessageException
              ? e.message
              : userFacingErrorMessage(e, currentAppLocalizations);
          if (preloadInvoke != null) {
            handoffFailure = (e, s);
          }
          rethrow;
        }
        if (!currentBuild()) {
          setupFailed = true;
          return;
        }
        globalState.lastConfigMd5 = yamlMd5;
        globalState.lastConfigCounts = realProfile.counts;
        _appliedInputs = inputs;
        _appliedProfile = version;
        _groupsPending = false;
        _rejectedReason = null;
        if (system.isAndroid) {
          await preferences.saveAppliedConfigMd5(yamlMd5);
        }
        if (!currentBuild()) return;
        await coreModeApplied(realPatchConfig.mode);
        await refreshGroups();
      },
      silence: true,
      tag: !silence ? LoadingTag.proxies : null,
    );
    _lastPushDuration = pushWatch.elapsed;
    if (changed) return retry();
    if (handoffFailure != null) {
      Error.throwWithStackTrace(handoffFailure!.$1, handoffFailure!.$2);
    }
    if (setupFailed || profileFailed || !currentBuild()) {
      return _SetupTaskResult.failed;
    }
    return _SetupTaskResult.completed;
  }
}
