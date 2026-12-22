import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/spill.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/vps2vpn/simple_mode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart';
import 'package:riverpod/riverpod.dart';
import 'package:yaml/yaml.dart';

import '../helpers/app_paths.dart';
import '../helpers/preferences.dart';
import '../helpers/test_profiles.dart';

class _MockCoreHandlerInterface extends Mock implements CoreHandlerInterface {}

class _PausedAuthorization extends SetupAction {
  final entered = Completer<void>();
  final answer = Completer<AuthorizeCode>();

  @override
  Future<AuthorizeCode> authorizeCore() {
    entered.complete();
    return answer.future;
  }
}

class _PausedDownload extends ProfilesAction {
  _PausedDownload({this.waitFor});

  final Future<void>? waitFor;
  final entered = Completer<void>();

  @override
  Future<Profile?> downloadMissingProfile(Profile profile) async {
    if (!entered.isCompleted) entered.complete();
    await waitFor;
    return profile;
  }
}

// downloadMissingProfile checks the file system before it refreshes, so its
// failure tests need appPath to resolve to a real, writable directory.
class _ListenerHandoffFailureSetupAction extends SetupAction {
  final List<bool> coreRunningCalls = [];

  @override
  Future<void> setCoreRunning(bool running) async {
    coreRunningCalls.add(running);
    if (running) {
      throw StateError('listener handoff failed');
    }
  }
}

class _MessageFailureSetupAction extends SetupAction {
  final List<bool> coreRunningCalls = [];

  @override
  Future<void> setCoreRunning(bool running) async {
    coreRunningCalls.add(running);
  }
}

class _UnflooredDebounceSetupAction extends SetupAction {
  @override
  Duration get minApplyDebounce => Duration.zero;
}

class _CappedDebounceSetupAction extends _UnflooredDebounceSetupAction {
  @override
  Duration get maxApplyDebounce => const Duration(milliseconds: 300);
}

class TestCommonAction extends CommonAction {
  int trafficUpdates = 0;

  @override
  Future<void> updateTraffic() async {
    trafficUpdates++;
  }
}

class TestSetupAction extends SetupAction {
  @override
  bool usesAndroidVpn = true;

  final List<bool> coreRunningCalls = [];
  final List<Completer<void>> pendingCoreCalls = [];
  int trafficResets = 0;
  int applyProfileCalls = 0;
  final List<bool> appliedForce = [];
  bool blockCoreCalls = false;
  Error? coreRunningError;
  Error? applyError;
  final Set<bool> unansweredCoreCalls = {};
  int authorizeCalls = 0;
  AuthorizeCode authorizeResult = AuthorizeCode.none;
  DateTime? serviceStart;

  @override
  Future<DateTime?> serviceStartTime() async => serviceStart;

  @override
  Duration get minApplyDebounce => const Duration(milliseconds: 100);

  @override
  Future<AuthorizeCode> authorizeCore() async {
    authorizeCalls++;
    return authorizeResult;
  }

  @override
  Future<void> setCoreRunning(bool running) async {
    coreRunningCalls.add(running);
    if (blockCoreCalls) {
      final gate = Completer<void>();
      pendingCoreCalls.add(gate);
      await gate.future;
    }
    final error = coreRunningError;
    if (error != null) {
      throw error;
    }
    if (unansweredCoreCalls.contains(running)) {
      throw const CoreMethodException(code: 'no_response', message: '');
    }
  }

  @override
  void resetCoreTraffic() => trafficResets++;

  @override
  Future<bool> applyProfile({
    bool silence = false,
    bool force = false,
    Future<void> Function()? preloadInvoke,
  }) async {
    applyProfileCalls++;
    appliedForce.add(force);
    if (applyError case final error?) {
      throw error;
    }
    await preloadInvoke?.call();
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    registerFallbackValue(
      const SetupParams(
        selectedMap: {},
        options: CoreOptions(testUrl: ''),
      ),
    );
    registerFallbackValue(const SetupBase(path: '', overlay: ''));
    registerFallbackValue(
      const UpdateParams(
        tun: Tun(),
        mixedPort: 7890,
        allowLan: false,
        findProcessMode: FindProcessMode.strict,
        mode: Mode.rule,
        logLevel: LogLevel.info,
        ipv6: false,
        tcpConcurrent: false,
        externalController: ExternalControllerStatus.close,
        unifiedDelay: false,
        options: CoreOptions(testUrl: ''),
      ),
    );
  });

  late TestSetupAction action;
  late ProviderContainer container;

  setUp(() {
    action = TestSetupAction();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        setupActionProvider.overrideWith(() => action),
        commonActionProvider.overrideWith(TestCommonAction.new),
      ],
    );
    globalState.container = container;
    globalState.needInitStatus = true;
    container.read(setupActionProvider.notifier);
  });

  tearDown(() async {
    action.blockCoreCalls = false;
    action.coreRunningError = null;
    action.unansweredCoreCalls.clear();
    for (final gate in action.pendingCoreCalls) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
    await container.read(setupActionProvider.notifier).setRunning(false);
    container.dispose();
    globalState.needInitStatus = true;
  });

  void markInitialized() {
    container.read(initProvider.notifier).value = true;
  }

  group('setRunning gating', () {
    test('ignores a start request before initialization completes', () async {
      await container.read(setupActionProvider.notifier).setRunning(true);

      expect(action.coreRunningCalls, isEmpty);
      expect(container.read(runTimeProvider), isNull);
    });

    test('an initialize request bypasses the init gate', () async {
      await container
          .read(setupActionProvider.notifier)
          .setRunning(true, initialize: true);

      expect(action.coreRunningCalls, [true]);
      expect(action.applyProfileCalls, 1);
      expect(globalState.needInitStatus, isFalse);
    });

    test('safe mode runs the profile but never touches the listener', () async {
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          commonActionProvider.overrideWith(TestCommonAction.new),
          safeModeProvider.overrideWithValue(true),
        ],
      );
      addTearDown(scoped.dispose);
      globalState.container = scoped;
      scoped.read(setupActionProvider.notifier);

      await scoped
          .read(setupActionProvider.notifier)
          .setRunning(true, initialize: true);

      expect(scopedAction.coreRunningCalls, isEmpty);
      expect(scopedAction.applyProfileCalls, 1);
      expect(scoped.read(isStartProvider), isTrue);

      await scoped.read(setupActionProvider.notifier).setRunning(false);

      expect(scopedAction.coreRunningCalls, isEmpty);
      expect(scoped.read(isStartProvider), isFalse);
    });

    test('starts the core once initialization is done', () async {
      markInitialized();

      await container.read(setupActionProvider.notifier).setRunning(true);

      expect(action.coreRunningCalls, [true]);
      expect(container.read(runTimeProvider), isNotNull);
    });

    test('a stop request is never gated on initialization', () async {
      await container.read(setupActionProvider.notifier).setRunning(false);

      expect(action.coreRunningCalls, [false]);
    });
  });

  group('run failures', () {
    test('a start the core rejects stops reporting a run time', () async {
      markInitialized();
      action.coreRunningError = StateError('start failed');

      await expectLater(
        container.read(setupActionProvider.notifier).setRunning(true),
        throwsStateError,
      );

      expect(container.read(runTimeProvider), isNull);
    });

    test(
      'a stop the core rejects keeps the run time it started with',
      () async {
        markInitialized();
        await container.read(setupActionProvider.notifier).setRunning(true);
        action.coreRunningError = StateError('stop failed');

        await expectLater(
          container.read(setupActionProvider.notifier).setRunning(false),
          throwsStateError,
        );

        expect(container.read(runTimeProvider), isNotNull);
      },
    );

    final unanswered = isA<CoreMethodException>().having(
      (error) => error.code,
      'code',
      'no_response',
    );

    test('a start the core leaves unanswered fails and is undone', () async {
      markInitialized();
      action.unansweredCoreCalls.add(true);

      await expectLater(
        container.read(setupActionProvider.notifier).setRunning(true),
        throwsA(unanswered),
      );

      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
      expect(container.read(runningVpnOptionsProvider), isNull);
    });

    test('a stop the core leaves unanswered fails but stays stopped', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      action.unansweredCoreCalls.add(false);

      await expectLater(setup.setRunning(false), throwsA(unanswered));

      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
      expect(container.read(runningVpnOptionsProvider), isNull);
      expect(action.trafficResets, 1);
    });

    test('a VPN restart cannot reconnect after an unanswered stop', () async {
      markInitialized();
      await action.setRunning(true);
      action.unansweredCoreCalls.add(false);

      await expectLater(action.restartVpn(), throwsA(unanswered));

      expect(action.coreRunningCalls, [true, false]);
      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runningVpnOptionsProvider), isNull);
    });

    test(
      'a rejected VPN stop keeps the original run without restarting',
      () async {
        markInitialized();
        await action.setRunning(true);
        final options = container.read(runningVpnOptionsProvider);
        action.coreRunningError = StateError('stop failed');

        await expectLater(action.restartVpn(), throwsStateError);

        expect(action.coreRunningCalls, [true, false]);
        expect(container.read(isStartProvider), isTrue);
        expect(container.read(runningVpnOptionsProvider), options);
      },
    );

    test(
      'an initial start the core leaves unanswered is stopped again',
      () async {
        action.unansweredCoreCalls.add(true);

        final applied = await container
            .read(setupActionProvider.notifier)
            .setRunning(true, initialize: true);

        expect(applied, isFalse);
        expect(action.coreRunningCalls, [true, false]);
        expect(container.read(isStartProvider), isFalse);
        expect(container.read(runningVpnOptionsProvider), isNull);
      },
    );

    test('an initial start that fails says why as it turns back', () async {
      loadAppLocalizations(const Locale('en'));
      final banners = <String>[];
      final print = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        const prefix = '[APP] banner: ';
        if (message != null && message.startsWith(prefix)) {
          banners.add(message.substring(prefix.length));
        }
      };
      addTearDown(() => debugPrint = print);
      action.applyError = StateError('authorization helper failed');

      final applied = await container
          .read(setupActionProvider.notifier)
          .setRunning(true, initialize: true);

      expect(applied, isFalse);
      expect(container.read(isStartProvider), isFalse);
      expect(banners, ['Bad state: authorization helper failed']);
    });
  });

  group('stop cleanup', () {
    test('resets traffic counters', () async {
      markInitialized();
      await container.read(setupActionProvider.notifier).setRunning(true);
      container.read(totalTrafficProvider.notifier).value = const Traffic(
        up: 10,
        down: 20,
      );

      await container.read(setupActionProvider.notifier).setRunning(false);

      expect(action.trafficResets, 1);
      expect(container.read(trafficsProvider).list, isEmpty);
      expect(container.read(totalTrafficProvider), const Traffic());
      expect(container.read(runTimeProvider), isNull);
    });
  });

  group('run time ticker', () {
    late ProviderContainer scoped;

    // Built inside each test, on its fake clock: futures made there never
    // settle in the shared tearDown.
    SetupAction buildScoped() {
      scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(TestSetupAction.new),
          commonActionProvider.overrideWith(TestCommonAction.new),
          // Bypassing private addresses computes the routes in Isolate.run, which
          // the fake clock never lets finish.
          networkSettingProvider.overrideWithBuild(
            (_, _) => const NetworkProps(bypassPrivateRoute: false),
          ),
        ],
      );
      addTearDown(scoped.dispose);
      globalState.container = scoped;
      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(showTrayTitle: false));
      scoped.read(initProvider.notifier).value = true;
      return scoped.read(setupActionProvider.notifier);
    }

    int trafficUpdates() =>
        (scoped.read(commonActionProvider.notifier) as TestCommonAction)
            .trafficUpdates;

    void setVisible(bool visible) =>
        scoped.read(appVisibleProvider.notifier).value = visible;

    testWidgets('reads traffic only while the app is visible', (tester) async {
      final setup = buildScoped();
      await setup.setRunning(true);
      expect(trafficUpdates(), 1);

      await tester.pump(const Duration(seconds: 2));
      expect(trafficUpdates(), 3);

      setVisible(false);
      await tester.pump(const Duration(seconds: 5));
      expect(trafficUpdates(), 3);
      expect(scoped.read(isStartProvider), isTrue);

      setVisible(true);
      await tester.pump();
      expect(trafficUpdates(), 4);
      await tester.pump(const Duration(seconds: 1));
      expect(trafficUpdates(), 5);

      await setup.setRunning(false);
    });

    testWidgets('a lost Core session stops the clock for good', (tester) async {
      final setup = buildScoped();
      await setup.setRunning(true);
      await tester.pump(const Duration(seconds: 2));

      setup.onCoreLost();
      final updates = trafficUpdates();
      await tester.pump(const Duration(seconds: 3));

      expect(scoped.read(runTimeProvider), isNull);
      expect(trafficUpdates(), updates);
      expect(scoped.read(isStartProvider), isFalse);
    });

    testWidgets('a start while hidden waits for the app to be shown', (
      tester,
    ) async {
      final setup = buildScoped();
      setVisible(false);
      await setup.setRunning(true);
      await tester.pump(const Duration(seconds: 3));

      expect(scoped.read(runTimeProvider), isNotNull);
      expect(trafficUpdates(), 0);

      setVisible(true);
      await tester.pump();
      expect(trafficUpdates(), 1);

      await setup.setRunning(false);
    });

    testWidgets('the macOS menu bar title keeps traffic coming while hidden', (
      tester,
    ) async {
      final setup = buildScoped();
      setVisible(false);
      await setup.setRunning(true);
      await tester.pump(const Duration(seconds: 2));
      expect(trafficUpdates(), 0);

      scoped
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(showTrayTitle: true));
      await tester.pump(const Duration(seconds: 2));

      expect(trafficUpdates(), system.isMacOS ? 3 : 0);

      await setup.setRunning(false);
    });
  });

  group('suspend', () {
    test('skips starting the core on an excluded SSID', () async {
      container.dispose();
      action = TestSetupAction();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => action),
          commonActionProvider.overrideWith(TestCommonAction.new),
          excludeSSIDsProvider.overrideWithValue(const ['Office Wi-Fi']),
        ],
      );
      globalState.container = container;
      container.read(initProvider.notifier).value = true;
      container.read(currentSSIDProvider.notifier).value = 'Office Wi-Fi';

      await container.read(setupActionProvider.notifier).setRunning(true);

      expect(action.coreRunningCalls, isEmpty);
      expect(container.read(runningVpnOptionsProvider), isNull);
    });

    test('an excluded SSID parks a run and leaving it resumes', () async {
      container.dispose();
      action = TestSetupAction();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => action),
          commonActionProvider.overrideWith(TestCommonAction.new),
          excludeSSIDsProvider.overrideWithValue(const ['Office Wi-Fi']),
        ],
      );
      globalState.container = container;
      container.read(initProvider.notifier).value = true;
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      action.coreRunningCalls.clear();

      container.read(currentSSIDProvider.notifier).value = 'Office Wi-Fi';
      setup.syncSuspend();
      await Future<void>.delayed(const Duration(milliseconds: 700));

      expect(action.coreRunningCalls, [false]);
      expect(container.read(isStartProvider), isTrue);
      expect(container.read(runningVpnOptionsProvider), isNull);

      container.read(currentSSIDProvider.notifier).value = 'Home';
      setup.syncSuspend();
      await Future<void>.delayed(const Duration(milliseconds: 700));

      expect(action.coreRunningCalls, [false, true]);
      expect(
        container.read(runningVpnOptionsProvider),
        await container.read(vpnOptionsProvider.future),
      );
    });

    test('an SSID change leaves a stopped run alone', () async {
      markInitialized();
      container.read(setupActionProvider.notifier).syncSuspend();
      await Future<void>.delayed(const Duration(milliseconds: 700));

      expect(action.coreRunningCalls, isEmpty);
    });

    test('still stops the core on an excluded SSID', () async {
      container.dispose();
      action = TestSetupAction();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => action),
          commonActionProvider.overrideWith(TestCommonAction.new),
          excludeSSIDsProvider.overrideWithValue(const ['Office Wi-Fi']),
        ],
      );
      globalState.container = container;
      container.read(currentSSIDProvider.notifier).value = 'Office Wi-Fi';

      await container.read(setupActionProvider.notifier).setRunning(false);

      expect(action.coreRunningCalls, [false]);
    });
  });

  group('running vpn options', () {
    test(
      'Android proxy-only starts with excluded routes but VPN still refuses them',
      () async {
        markInitialized();
        final setup = container.read(setupActionProvider.notifier);
        container
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                tun: const Tun(routeExcludeAddress: ['0.0.0.0/0', '::/0']),
              ),
            );
        container
            .read(vpnSettingProvider.notifier)
            .update((state) => state.copyWith(enable: false));

        await setup.setRunning(true);
        expect(action.coreRunningCalls, [true]);
        expect(container.read(runningVpnOptionsProvider)?.enable, isFalse);
        expect(container.read(sharedStateProvider).vpnOptions?.enable, isFalse);
        await setup.setRunning(false);

        container
            .read(vpnSettingProvider.notifier)
            .update((state) => state.copyWith(enable: true));
        await expectLater(
          setup.setRunning(true),
          throwsA(isA<InvalidVpnRoutes>()),
        );
        expect(container.read(sharedStateProvider).vpnOptions, isNull);
        expect(action.coreRunningCalls, [true, false]);
        expect(container.read(isStartProvider), isFalse);
      },
    );

    test('a start keeps what the service starts with until a stop', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      final started = await container.read(vpnOptionsProvider.future);

      await setup.setRunning(true);
      container
          .read(vpnSettingProvider.notifier)
          .update((state) => state.copyWith(ipv6: !state.ipv6));

      expect(container.read(runningVpnOptionsProvider), started);

      await setup.setRunning(false);

      expect(container.read(runningVpnOptionsProvider), isNull);
    });

    test('a start the core rejects keeps nothing', () async {
      markInitialized();
      action.coreRunningError = StateError('listener refused');

      await expectLater(
        container.read(setupActionProvider.notifier).setRunning(true),
        throwsStateError,
      );

      expect(container.read(runningVpnOptionsProvider), isNull);
    });

    test(
      'invalid edited routes never prevent disconnect or become a new run',
      () async {
        markInitialized();
        final setup = container.read(setupActionProvider.notifier);
        await setup.setRunning(true);
        container
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                tun: const Tun(routeExcludeAddress: ['0.0.0.0/0', '::/0']),
              ),
            );
        await setup.setRunning(false);
        expect(action.coreRunningCalls, [true, false]);
        await expectLater(
          setup.setRunning(true),
          throwsA(isA<InvalidVpnRoutes>()),
        );
        expect(container.read(isStartProvider), isFalse);
        expect(action.coreRunningCalls, [true, false]);
        action.usesAndroidVpn = false;
        await setup.setRunning(true);
        expect(action.coreRunningCalls, [true, false, true]);
      },
    );

    test('a restart stops and starts with the current options', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      container
          .read(vpnSettingProvider.notifier)
          .update((state) => state.copyWith(ipv6: !state.ipv6));

      await setup.restartVpn();

      expect(action.coreRunningCalls, [true, false, true]);
      expect(container.read(isStartProvider), isTrue);
      expect(
        container.read(runningVpnOptionsProvider),
        await container.read(vpnOptionsProvider.future),
      );
    });

    test('a restart never starts a stopped run', () async {
      markInitialized();

      await container.read(setupActionProvider.notifier).restartVpn();

      expect(action.coreRunningCalls, isEmpty);
      expect(container.read(isStartProvider), isFalse);
    });
  });

  group('latest-intent arbitration', () {
    for (final running in [false, true]) {
      final command = running ? 'start' : 'stop';
      test('a newer $command supersedes a pending VPN restart', () async {
        markInitialized();
        await action.setRunning(true);
        action.blockCoreCalls = true;

        final restart = action.restartVpn();
        await Future<void>.delayed(Duration.zero);
        expect(action.pendingCoreCalls, hasLength(1));
        final latest = action.setRunning(running);
        action.blockCoreCalls = false;
        action.pendingCoreCalls.single.complete();
        await restart;
        await latest;

        expect(action.coreRunningCalls, [true, false, running]);
        expect(container.read(isStartProvider), running);
        expect(container.read(runningVpnOptionsProvider) != null, running);
      });
    }

    test('a superseded stop does not run the post-stop cleanup', () async {
      markInitialized();
      final notifier = container.read(setupActionProvider.notifier);
      action.blockCoreCalls = true;

      final stopping = notifier.setRunning(false);
      await Future<void>.delayed(Duration.zero);
      final starting = notifier.setRunning(true);
      await Future<void>.delayed(Duration.zero);

      action.blockCoreCalls = false;
      for (final gate in action.pendingCoreCalls) {
        if (!gate.isCompleted) {
          gate.complete();
        }
      }
      await Future.wait([stopping, starting]);

      expect(action.coreRunningCalls, [false, true]);
      expect(action.trafficResets, 0);
      expect(container.read(runTimeProvider), isNotNull);
    });

    test(
      'a superseded start the core leaves unanswered does not fail',
      () async {
        markInitialized();
        final notifier = container.read(setupActionProvider.notifier);
        action.blockCoreCalls = true;
        action.unansweredCoreCalls.add(true);

        final starting = notifier.setRunning(true);
        await Future<void>.delayed(Duration.zero);
        final stopping = notifier.setRunning(false);
        await Future<void>.delayed(Duration.zero);

        action.blockCoreCalls = false;
        for (final gate in action.pendingCoreCalls) {
          if (!gate.isCompleted) {
            gate.complete();
          }
        }

        expect(await Future.wait([starting, stopping]), [true, true]);
        expect(action.coreRunningCalls, [true, false]);
        expect(container.read(isStartProvider), isFalse);
      },
    );

    test('the newest request wins the local running state', () async {
      markInitialized();
      final notifier = container.read(setupActionProvider.notifier);

      await notifier.setRunning(true);
      expect(container.read(runTimeProvider), isNotNull);

      await notifier.setRunning(false);
      expect(container.read(runTimeProvider), isNull);

      await notifier.setRunning(true);
      expect(container.read(runTimeProvider), isNotNull);
      expect(action.coreRunningCalls, [true, false, true]);
    });
  });

  group('a lost Core session', () {
    test('ends the run here without a stop and keeps it to resume', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);

      setup.onCoreLost();

      expect(action.coreRunningCalls, [true]);
      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runTimeProvider), isNull);
      expect(container.read(runningVpnOptionsProvider), isNull);
      expect(setup.wantsRunning, isTrue);
    });

    test('a start it cut off cannot bring the run back', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      action.blockCoreCalls = true;
      action.unansweredCoreCalls.add(true);

      final starting = setup.setRunning(true);
      while (action.pendingCoreCalls.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      setup.onCoreLost();
      action.pendingCoreCalls.single.complete();

      expect(await starting, isTrue);
      expect(container.read(isStartProvider), isFalse);
      expect(container.read(runningVpnOptionsProvider), isNull);
      expect(setup.wantsRunning, isTrue);
    });

    test('a later stop is the run a restart keeps', () async {
      markInitialized();
      final setup = container.read(setupActionProvider.notifier);
      await setup.setRunning(true);
      setup.onCoreLost();

      await setup.setRunning(false);

      expect(setup.wantsRunning, isFalse);
    });

    test('leaves nothing to resume when no run was on', () {
      final setup = container.read(setupActionProvider.notifier);

      setup.onCoreLost();

      expect(setup.wantsRunning, isFalse);
    });
  });

  group('initStatus', () {
    test('is a no-op once the status has already been initialized', () async {
      globalState.needInitStatus = false;

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, isEmpty);
      expect(action.applyProfileCalls, 0);
    });

    test('starts the core when autoRun is enabled', () async {
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        autoRun: true,
      );

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, [true]);
      expect(globalState.needInitStatus, isFalse);
    });

    test('only applies the profile when autoRun is disabled', () async {
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        autoRun: false,
      );

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, isEmpty);
      expect(action.applyProfileCalls, 1);
    });

    test('takes over a run the service already has without pushing the config '
        'it runs again, which would make url-test groups re-pick', () async {
      final lastConfigMd5 = globalState.lastConfigMd5;
      addTearDown(() => globalState.lastConfigMd5 = lastConfigMd5);
      await mockPreferences({appliedConfigMd5Key: 'running'});
      action.serviceStart = DateTime.now().subtract(const Duration(minutes: 1));

      await container.read(setupActionProvider.notifier).initStatus();

      expect(action.coreRunningCalls, [true]);
      expect(action.appliedForce, [false]);
      expect(globalState.lastConfigMd5, 'running');
      expect(container.read(isStartProvider), isTrue);
    });
  });

  group('requestAdmin', () {
    test('never asks for authorization while tun is disabled', () async {
      expect(await action.requestAdmin(false), isTrue);

      expect(action.authorizeCalls, 0);
      expect(
        container.read(authorizedTunEnableProvider),
        TunAuthorizationState.none,
      );
    });

    test('safe mode never asks, whatever the tun setting says', () async {
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          safeModeProvider.overrideWithValue(true),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);

      expect(await scopedAction.requestAdmin(true), isTrue);
      expect(scopedAction.authorizeCalls, 0);
      expect(
        scoped.read(authorizedTunEnableProvider),
        TunAuthorizationState.none,
      );
    });

    test('does not ask again once the state left none', () async {
      container.read(authorizedTunEnableProvider.notifier).value =
          TunAuthorizationState.authorized;

      expect(await action.requestAdmin(true), isTrue);
      expect(action.authorizeCalls, 0);
    });

    test(
      'a successful authorization hands off instead of continuing',
      () async {
        action.authorizeResult = AuthorizeCode.success;

        expect(await action.requestAdmin(true), isFalse);
        expect(action.authorizeCalls, 1);
        expect(
          container.read(authorizedTunEnableProvider),
          TunAuthorizationState.authorized,
        );
      },
    );

    test('a platform without an authorization step continues inline', () async {
      action.authorizeResult = AuthorizeCode.none;

      expect(await action.requestAdmin(true), isTrue);
      expect(
        container.read(authorizedTunEnableProvider),
        TunAuthorizationState.authorized,
      );
    });

    test('vps2vpn: a failed authorization in simple mode puts the system '
        'proxy back', () async {
      vps2vpnUpstreamUi = false;
      addTearDown(() => vps2vpnUpstreamUi = true);
      loadAppLocalizations(const Locale('en'));
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith.tun(enable: true));
      container
          .read(networkSettingProvider.notifier)
          .update((s) => s.copyWith(systemProxy: false));
      action.authorizeResult = AuthorizeCode.error;

      expect(await action.requestAdmin(true), isTrue);
      expect(container.read(patchClashConfigProvider).tun.enable, isFalse);
      expect(container.read(networkSettingProvider).systemProxy, isTrue);
    });

    test('a failed authorization turns tun off and asks again on the next '
        'enable', () async {
      loadAppLocalizations(const Locale('en'));
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith.tun(enable: true));
      action.authorizeResult = AuthorizeCode.error;

      expect(await action.requestAdmin(true), isTrue);
      expect(container.read(patchClashConfigProvider).tun.enable, isFalse);
      expect(
        container.read(authorizedTunEnableProvider),
        TunAuthorizationState.none,
      );

      action.authorizeResult = AuthorizeCode.success;

      expect(await action.requestAdmin(true), isFalse);
      expect(action.authorizeCalls, 2);
    });
  });

  group('updateConfig', () {
    test('safe mode pushes tun disabled even once authorized', () async {
      final core = _MockCoreHandlerInterface();
      when(() => core.updateConfig(any())).thenAnswer((_) async {});
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          safeModeProvider.overrideWithValue(true),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped
          .read(patchClashConfigProvider.notifier)
          .update(
            (state) => state.copyWith(tun: state.tun.copyWith(enable: true)),
          );
      scoped.read(authorizedTunEnableProvider.notifier).value =
          TunAuthorizationState.authorized;

      await scopedAction.updateConfig();

      final params =
          verify(() => core.updateConfig(captureAny())).captured.single
              as UpdateParams;
      expect(params.tun.enable, isFalse);
      expect(scopedAction.authorizeCalls, 0);
    });

    test('safe mode closes the external controller', () async {
      final core = _MockCoreHandlerInterface();
      when(() => core.updateConfig(any())).thenAnswer((_) async {});
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          safeModeProvider.overrideWithValue(true),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped
          .read(patchClashConfigProvider.notifier)
          .update(
            (state) => state.copyWith(
              externalController: ExternalControllerStatus.open,
            ),
          );

      await scopedAction.updateConfig();

      final params =
          verify(() => core.updateConfig(captureAny())).captured.single
              as UpdateParams;
      expect(params.externalController, ExternalControllerStatus.close);
      expect(
        scoped.read(patchClashConfigProvider).externalController,
        ExternalControllerStatus.open,
      );
    });

    Future<UpdateParams> updateWith(PatchClashConfig patchConfig) async {
      final core = _MockCoreHandlerInterface();
      when(() => core.updateConfig(any())).thenAnswer((_) async {});
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped.read(patchClashConfigProvider.notifier).value = patchConfig;

      await scopedAction.updateConfig();

      return verify(() => core.updateConfig(captureAny())).captured.single
          as UpdateParams;
    }

    test('hands the Core the controller secret with the address', () async {
      final params = await updateWith(
        const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
          secret: 'abc',
        ),
      );

      expect(params.externalController, ExternalControllerStatus.open);
      expect(params.secret, 'abc');
    });

    test('never opens the controller without a secret', () async {
      final params = await updateWith(
        const PatchClashConfig(
          externalController: ExternalControllerStatus.open,
        ),
      );

      expect(params.externalController, ExternalControllerStatus.close);
    });
  });

  group('mode change', () {
    ({
      _MockCoreHandlerInterface core,
      TestSetupAction action,
      ProviderContainer container,
    })
    buildScoped({bool closeConnections = true}) {
      final core = _MockCoreHandlerInterface();
      when(() => core.updateConfig(any())).thenAnswer((_) async {});
      when(core.closeConnections).thenAnswer((_) async {});
      when(core.resetConnections).thenAnswer((_) async {});
      final scopedAction = TestSetupAction();
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(TestProfiles.new),
          setupActionProvider.overrideWith(() => scopedAction),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.read(setupActionProvider.notifier);
      scoped
          .read(appSettingProvider.notifier)
          .update(
            (state) => state.copyWith(closeConnections: closeConnections),
          );
      return (core: core, action: scopedAction, container: scoped);
    }

    Future<void> switchTo(ProviderContainer container, Mode mode) {
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mode: mode));
      return container.read(setupActionProvider.notifier).updateConfig();
    }

    test('closes the connections opened under the mode left', () async {
      final (:core, action: _, :container) = buildScoped();

      await switchTo(container, Mode.rule);
      verifyNever(core.closeConnections);

      await switchTo(container, Mode.direct);
      verify(core.closeConnections).called(1);

      await switchTo(container, Mode.direct);
      verifyNever(core.closeConnections);

      await switchTo(container, Mode.global);
      verify(core.closeConnections).called(1);
      verifyNever(core.resetConnections);
    });

    test('only resets them with auto close switched off', () async {
      final (:core, action: _, :container) = buildScoped(
        closeConnections: false,
      );

      await switchTo(container, Mode.rule);
      await switchTo(container, Mode.global);

      verify(core.resetConnections).called(1);
      verifyNever(core.closeConnections);
    });

    test('takes the mode a config push carried as the one running', () async {
      final (:core, :action, :container) = buildScoped();

      await action.coreModeApplied(Mode.global);
      await switchTo(container, Mode.global);
      verifyNever(core.closeConnections);

      await action.coreModeApplied(Mode.rule);
      verify(core.closeConnections).called(1);
    });

    test('a failed close does not fail the mode change', () async {
      final (:core, action: _, :container) = buildScoped();
      when(core.closeConnections).thenThrow(
        const CoreMethodException(code: 'timeout', message: 'no answer'),
      );

      await switchTo(container, Mode.rule);
      await switchTo(container, Mode.direct);

      final params =
          verify(() => core.updateConfig(captureAny())).captured.last
              as UpdateParams;
      expect(params.mode, Mode.direct);
      verify(core.closeConnections).called(1);
    });
  });

  group('recoverMissingProfile', () {
    ProviderContainer buildScoped(List<Profile> profiles, int? profileId) {
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles(profiles)),
          currentProfileIdProvider.overrideWithBuild((_, _) => profileId),
          setupActionProvider.overrideWith(TestSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      return scoped;
    }

    test('a dangling profile id falls back to the first profile', () {
      final profile = Profile.normal(label: 'p').copyWith(id: 1);
      final scoped = buildScoped([profile], 404);

      final recovered = scoped
          .read(setupActionProvider.notifier)
          .recoverMissingProfile();

      expect(recovered?.id, profile.id);
      expect(scoped.read(currentProfileIdProvider), profile.id);
    });

    test('no profiles keeps the stored id untouched', () {
      final scoped = buildScoped(const [], 404);

      expect(
        scoped.read(setupActionProvider.notifier).recoverMissingProfile(),
        isNull,
      );
      expect(scoped.read(currentProfileIdProvider), 404);
    });

    test('an unset id is the first-run state, not a dangling one', () {
      final profile = Profile.normal(label: 'p').copyWith(id: 1);
      final scoped = buildScoped([profile], null);

      expect(
        scoped.read(setupActionProvider.notifier).recoverMissingProfile(),
        isNull,
      );
      expect(scoped.read(currentProfileIdProvider), isNull);
    });
  });

  group('changeMode', () {
    test('records the requested mode', () {
      container.read(setupActionProvider.notifier).changeMode(Mode.direct);

      expect(container.read(patchClashConfigProvider).mode, Mode.direct);
    });

    test('simple mode never goes direct, advanced mode does', () {
      vps2vpnUpstreamUi = false;
      addTearDown(() => vps2vpnUpstreamUi = true);
      final setup = container.read(setupActionProvider.notifier);

      setup.changeMode(Mode.direct);
      expect(container.read(patchClashConfigProvider).mode, Mode.rule);

      container
          .read(appSettingProvider.notifier)
          .update((s) => s.copyWith(advancedMode: true));
      setup.changeMode(Mode.direct);
      expect(container.read(patchClashConfigProvider).mode, Mode.direct);
    });

    test('leaving global alone keeps the selected group', () {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(id: 1, currentGroupName: 'Manual');
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupActionProvider.overrideWith(TestSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      scoped.read(setupActionProvider.notifier).changeMode(Mode.rule);

      expect(scoped.read(currentProfileProvider)?.currentGroupName, 'Manual');
    });

    test('global mode also selects the global group', () {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(id: 1, currentGroupName: 'Manual');
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupActionProvider.overrideWith(TestSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      scoped.read(setupActionProvider.notifier).changeMode(Mode.global);

      expect(scoped.read(patchClashConfigProvider).mode, Mode.global);
      expect(
        scoped.read(currentProfileProvider)?.currentGroupName,
        GroupName.GLOBAL.name,
      );
    });
  });

  group('applyProfileDebounce', () {
    test('collapses a burst into a single apply', () async {
      final notifier = container.read(setupActionProvider.notifier);

      notifier.applyProfileDebounce(force: true);
      notifier.applyProfileDebounce(force: true);
      notifier.applyProfileDebounce(force: true);
      expect(action.applyProfileCalls, 0);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(action.applyProfileCalls, 1);
    });

    test('a forced apply stays forced when a plain one follows', () async {
      final notifier = container.read(setupActionProvider.notifier);

      notifier.applyProfileDebounce(force: true);
      notifier.applyProfileDebounce();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      notifier.applyProfileDebounce();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(action.appliedForce, [true, false]);
    });

    test('a stop cancels a pending apply', () async {
      markInitialized();
      final notifier = container.read(setupActionProvider.notifier);

      notifier.applyProfileDebounce(force: true);
      await notifier.setRunning(false);

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(action.applyProfileCalls, 0);

      notifier.applyProfileDebounce();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(action.appliedForce, [false]);
    });
  });

  group('applyIfGlobalRulesUsed', () {
    for (final (name, profile, applies) in [
      ('a profile without a script', Profile.normal(label: 'p'), true),
      (
        'a profile running a script',
        Profile.normal(label: 'p').copyWith(scriptId: 1),
        true,
      ),
      ('a custom profile', Profile.custom(label: 'p'), false),
    ]) {
      test('${applies ? 'applies' : 'leaves alone'} $name', () async {
        final setupAction = TestSetupAction();
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupActionProvider.overrideWith(() => setupAction),
          ],
        );
        addTearDown(scoped.dispose);

        scoped.read(setupActionProvider.notifier).applyIfGlobalRulesUsed();
        await Future<void>.delayed(const Duration(milliseconds: 300));

        expect(setupAction.applyProfileCalls, applies ? 1 : 0);
      });
    }
  });

  group('_setupConfig via the real SetupAction', () {
    late Directory tempDir;
    late String? originalLastConfigMd5;

    setUpAll(() async {
      tempDir = Directory.systemTemp.createTempSync('setup_action_test');
      await useAppPaths(tempDir);
      loadAppLocalizations(const Locale('en'));
      originalLastConfigMd5 = globalState.lastConfigMd5;
      globalState.packageInfo = PackageInfo(
        appName: 'FlClash',
        packageName: 'com.follow.clash',
        version: '0.0.0',
        buildNumber: '0',
      );
    });

    tearDownAll(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    tearDown(() {
      globalState.lastConfigMd5 = originalLastConfigMd5;
    });

    // profileId: null routes getProfile/setupState around the database and
    // Core.getConfig, isolating the behavior under test.
    const nullProfileSetupState = SetupState(
      profileId: null,
      profileLastUpdateDate: null,
      profileType: ProfileType.file,
      rules: [],
      proxyGroups: [],
      addedRules: [],
      script: null,
      overrides: ProfileOverrides(),
    );

    test('unchanged YAML keeps the groups testable after a refresh', () async {
      final profile = Profile.normal(label: 'Fixture');
      final core = _MockCoreHandlerInterface();
      when(() => core.setupConfig(any())).thenAnswer((_) async {});
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          profilesActionProvider.overrideWith(_PausedDownload.new),
          setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final action = scoped.read(setupActionProvider.notifier);
      expect(await action.applyProfile(force: true), isTrue);
      const group = Group(type: GroupType.Selector, name: 'Fixture');
      scoped.read(groupsProvider.notifier).value = ProfileGroups(
        groupProfileKey(profile),
        const [group],
      );
      final refreshed = profile.copyWith(lastUpdateDate: DateTime.utc(2026));
      scoped.read(profilesProvider.notifier).put(refreshed);
      expect(await action.applyProfile(), isTrue);
      final groups = scoped.read(groupsProvider) as ProfileGroups;
      expect(groups.profile, groupProfileKey(refreshed));
      expect(groups.single, group);
      verify(() => core.setupConfig(any())).called(1);
    });

    test(
      'authorization uses current patch settings after the prompt',
      () async {
        final profile = Profile.normal(label: 'Example profile');
        final setup = _PausedAuthorization();
        final core = _MockCoreHandlerInterface();
        when(() => core.getProfileBase(any())).thenAnswer(
          (_) async => const ProfileBase(config: {}, digest: 'example'),
        );
        SetupParams? pushed;
        when(() => core.setupConfig(any())).thenAnswer((call) async {
          pushed = call.positionalArguments.single as SetupParams;
        });
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            profilesActionProvider.overrideWith(_PausedDownload.new),
            setupStateProvider.overrideWith(
              (_, id) => nullProfileSetupState.copyWith(profileId: id),
            ),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(() => setup),
          ],
        );
        addTearDown(scoped.dispose);
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (s) => s.copyWith(
                mixedPort: 18080,
                tun: s.tun.copyWith(enable: true),
              ),
            );
        final applying = scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);
        await setup.entered.future;
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (s) => s.copyWith(
                mixedPort: 18081,
                mode: Mode.global,
                tun: s.tun.copyWith(enable: false),
              ),
            );
        setup.answer.complete(AuthorizeCode.none);
        expect(await applying, isTrue);
        final overlay = loadYaml(pushed!.base!.overlay) as Map;
        expect(overlay['mixed-port'], 18081);
        expect(overlay['mode'], 'global');
        expect((overlay['tun'] as Map)['enable'], isFalse);
      },
    );

    test(
      'a profile switch during authorization rejects the old apply',
      () async {
        final a = Profile.normal(label: 'Account A');
        final b = Profile.normal(label: 'Account B');
        final setup = _PausedAuthorization();
        final core = _MockCoreHandlerInterface();
        final built = <int?>[];
        when(() => core.getProfileBase(any())).thenAnswer(
          (_) async => const ProfileBase(config: {}, digest: 'example'),
        );
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([a, b])),
            currentProfileIdProvider.overrideWithBuild((_, _) => a.id),
            profilesActionProvider.overrideWith(_PausedDownload.new),
            setupStateProvider.overrideWith((_, id) {
              built.add(id);
              return nullProfileSetupState.copyWith(profileId: id);
            }),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(() => setup),
          ],
        );
        addTearDown(scoped.dispose);
        // The app watches the selection. Keep this auto-dispose override
        // alive across the second apply's asynchronous profile build too.
        scoped.listen(currentProfileIdProvider, (_, _) {});
        scoped
            .read(patchClashConfigProvider.notifier)
            .update((s) => s.copyWith.tun(enable: true));
        final action = scoped.read(setupActionProvider.notifier);
        final applying = action.applyProfile(force: true);
        await setup.entered.future;
        scoped.read(currentProfileIdProvider.notifier).value = b.id;
        setup.answer.complete(AuthorizeCode.none);
        expect(await applying, isFalse);
        expect(built, isEmpty);
        verifyNever(() => core.setupConfig(any()));
        expect(await action.applyProfile(force: true), isTrue);
        expect(built, [b.id]);
        verify(() => core.setupConfig(any())).called(1);
      },
    );

    test(
      'a profile switch during missing-file download rejects the old apply',
      () async {
        final a = Profile.normal(label: 'Account A');
        final b = Profile.normal(label: 'Account B');
        final gate = Completer<void>();
        final download = _PausedDownload(waitFor: gate.future);
        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([a, b])),
            currentProfileIdProvider.overrideWithBuild((_, _) => a.id),
            profilesActionProvider.overrideWith(() => download),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        final applying = scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);
        await download.entered.future;
        scoped.read(currentProfileIdProvider.notifier).value = b.id;
        gate.complete();
        expect(await applying, isFalse);
        verifyNever(() => core.setupConfig(any()));
      },
    );

    for (final cache in [null, '', 'proxies: []']) {
      test('offline setup needs a nonempty subscription cache (size '
          '${cache?.length})', () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        if (cache != null) await (await profile.file).writeAsString(cache);
        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        var preloadRan = false;
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        final setup = scoped.read(setupActionProvider.notifier);
        final applied = await setup.applyProfile(
          force: true,
          preloadInvoke: () async {
            preloadRan = true;
          },
        );
        if (cache == null || cache.isEmpty) {
          expect(applied, isFalse);
          expect(preloadRan, isFalse);
          scoped.read(initProvider.notifier).value = true;
          await expectLater(
            setup.setRunning(true),
            throwsA(isA<MessageException>()),
          );
          verifyNever(() => core.startListener());
          verifyNever(() => core.setupConfig(any()));
          expect(scoped.read(isStartProvider), isFalse);
          await (await profile.file).writeAsString('proxies: []');
          expect(await setup.applyProfile(force: true), isTrue);
        } else {
          expect(applied, isTrue);
          expect(preloadRan, isTrue);
        }
        verify(() => core.setupConfig(any())).called(1);
      });
    }

    test(
      'provider directories it cannot create leave the config applied',
      () async {
        final profile = Profile.normal(label: 'p', url: 'http://127.0.0.1:9/');
        await (await profile.file).writeAsString('proxies: []');
        final providersRoot = File(await appPath.getProvidersRootPath());
        final earlierRoot = Directory(providersRoot.path);
        if (await earlierRoot.exists()) {
          await earlierRoot.delete(recursive: true);
        }
        await providersRoot.parent.create(recursive: true);
        await providersRoot.writeAsString('');
        addTearDown(() => providersRoot.delete());
        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isTrue);
        verify(() => core.setupConfig(any())).called(1);
      },
    );

    test(
      'a failed build blocks manual connect until a retry succeeds',
      () async {
        // An empty config is valid to the core and has no rules, so with TUN
        // on it would send everything DIRECT. The last good config stays.
        final profile = Profile.normal(label: 'p');
        final core = _MockCoreHandlerInterface();
        var broken = true;
        when(() => core.getProfileBase(any())).thenAnswer((_) async {
          if (broken) throw Exception('broken yaml');
          return const ProfileBase(config: {}, digest: 'repaired');
        });
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        when(() => core.getExternalProviders()).thenAnswer((_) async => []);
        when(
          () => core.getProxies(),
        ).thenAnswer((_) async => const ProxiesData(all: [], proxies: {}));
        when(() => core.startListener()).thenAnswer((_) async {});
        when(() => core.stopListener()).thenAnswer((_) async {});
        when(() => core.resetTraffic()).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            commonActionProvider.overrideWith(TestCommonAction.new),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final setup = scoped.read(setupActionProvider.notifier);
        expect(await setup.applyProfile(force: true), isFalse);
        scoped.read(initProvider.notifier).value = true;
        await expectLater(
          setup.setRunning(true),
          throwsA(isA<MessageException>()),
        );
        verify(() => core.getProfileBase(any())).called(2);
        verifyNever(() => core.setupConfig(any()));
        verifyNever(() => core.startListener());
        expect(scoped.read(isStartProvider), isFalse);
        expect(scoped.read(currentProfileIdProvider), profile.id);

        broken = false;
        expect(await setup.setRunning(true), isTrue);
        verifyInOrder([
          () => core.setupConfig(any()),
          () => core.startListener(),
        ]);
        await setup.setRunning(false);
      },
    );

    test(
      'a config write failure reports setup as failed without calling core',
      () async {
        final configPath = await appPath.configFilePath;
        final configFile = File(configPath);
        if (await configFile.exists()) {
          await configFile.delete();
        }
        final configAsDirectory = Directory(configPath);
        await configAsDirectory.create(recursive: true);

        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        try {
          final succeeded = await scoped
              .read(setupActionProvider.notifier)
              .applyProfile(force: true);

          expect(succeeded, isFalse);
          verifyNever(() => core.setupConfig(any()));
        } finally {
          await configAsDirectory.delete(recursive: true);
        }
      },
    );

    test(
      'safe mode writes a closed external controller into the profile',
      () async {
        final profile = Profile.normal(label: 'p');
        final core = _MockCoreHandlerInterface();
        when(
          () => core.getProfileBase(any()),
        ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
        String? pushedConfig;
        when(() => core.setupConfig(any())).thenAnswer((invocation) async {
          final params = invocation.positionalArguments.single as SetupParams;
          pushedConfig = params.base?.overlay;
        });
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(SetupAction.new),
            safeModeProvider.overrideWithValue(true),
          ],
        );
        addTearDown(scoped.dispose);
        scoped
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                externalController: ExternalControllerStatus.open,
              ),
            );

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isTrue);
        expect(pushedConfig, contains('external-controller: ""'));
        expect(pushedConfig, isNot(contains('9090')));
      },
    );

    test('leaving an editor rebuilds the profile only once its inputs '
        'differ from the applied config', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      when(
        () => core.getProfileBase(any()),
      ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
      when(() => core.setupConfig(any())).thenAnswer((_) async {});
      var setupState = nullProfileSetupState.copyWith(profileId: profile.id);
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith((_, _) => setupState),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      Future<void> leaveEditor() async {
        setupAction.autoApplyProfile();
        SchedulerBinding.instance
          ..handleBeginFrame(null)
          ..handleDrawFrame();
        await pumpEventQueue();
      }

      await setupAction.applyProfile(force: true);
      verify(() => core.getProfileBase(any())).called(1);

      await leaveEditor();
      verifyNever(() => core.getProfileBase(any()));

      setupState = setupState.copyWith(exitTargets: {'MATCH': 'DIRECT'});
      scoped.invalidate(setupStateProvider);
      await leaveEditor();
      verify(() => core.getProfileBase(any())).called(1);
      // Queued behind the rebuild: one that outlasts the pump would compare
      // against the md5 tearDown resets and push into a disposed container.
      await setupAction.applyProfile();
    });

    test('a debounced apply waits as long as the last push to the Core took, '
        'whatever an apply that sent nothing took since', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      when(
        () => core.getProfileBase(any()),
      ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
      when(() => core.setupConfig(any())).thenAnswer((_) async {
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(_UnflooredDebounceSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);

      await setupAction.applyProfile(force: true);
      await setupAction.applyProfile();
      verify(() => core.setupConfig(any())).called(1);
      clearInteractions(core);

      setupAction.applyProfileDebounce(silence: true, force: true);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      verifyNever(() => core.getProfileBase(any()));
      await Future<void>.delayed(const Duration(seconds: 1));
      verify(() => core.getProfileBase(any())).called(1);
      // Queued behind the forced push, so the container outlives it.
      await setupAction.applyProfile();
    });

    test('a slow push holds a debounced apply back no longer than the '
        'ceiling', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      when(
        () => core.getProfileBase(any()),
      ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
      when(() => core.setupConfig(any())).thenAnswer((_) async {
        await Future<void>.delayed(const Duration(seconds: 1));
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(_CappedDebounceSetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);

      await setupAction.applyProfile(force: true);
      clearInteractions(core);

      setupAction.applyProfileDebounce(silence: true, force: true);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      verify(() => core.getProfileBase(any())).called(1);
      await setupAction.applyProfile();
    });

    test('a config the Core already runs is not pushed again, while the start '
        'riding on it still opens the listeners', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      when(
        () => core.getProfileBase(any()),
      ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
      when(() => core.setupConfig(any())).thenAnswer((_) async {});
      when(() => core.isInit).thenAnswer((_) async => true);
      when(() => core.getExternalProviders()).thenAnswer((_) async => []);
      when(() => core.getProxies()).thenAnswer(
        (_) async => const ProxiesData(
          all: ['Proxy'],
          proxies: {
            'Proxy': <String, dynamic>{
              'name': 'Proxy',
              'type': 'Selector',
              'hidden': false,
              'all': ['HK-01'],
            },
            'HK-01': <String, dynamic>{'name': 'HK-01', 'type': 'ss'},
          },
        ),
      );
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, _) => nullProfileSetupState.copyWith(profileId: profile.id),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      await setupAction.applyProfile(force: true);
      final counts = globalState.lastConfigCounts;
      expect(counts, isNotNull);
      globalState.lastConfigCounts = null;

      scoped.read(groupsProvider.notifier).value = const [];
      verify(() => core.setupConfig(any())).called(1);
      clearInteractions(core);
      await scoped.read(coreActionProvider.notifier).initCore();
      expect(scoped.read(groupsProvider), isEmpty);
      verifyNever(() => core.getExternalProviders());

      var listenersOpened = false;
      final applied = await setupAction.applyProfile(
        preloadInvoke: () async {
          listenersOpened = true;
        },
      );

      expect(applied, isTrue);
      expect(listenersOpened, isTrue);
      expect(globalState.lastConfigCounts, counts);
      verifyNever(() => core.setupConfig(any()));
      verify(() => core.getExternalProviders()).called(1);
      expect(scoped.read(groupsProvider).single.name, 'Proxy');
    });

    test('a config the Core rejected is pushed again once reverted, and the '
        'groups follow the Core through both', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      Map<String, dynamic> global(List<String> all) => {
        'name': 'GLOBAL',
        'type': 'Selector',
        'hidden': true,
        'all': all,
      };
      final profileProxies = ProxiesData(
        all: const ['Proxy', 'GLOBAL'],
        proxies: {
          'Proxy': <String, dynamic>{
            'name': 'Proxy',
            'type': 'Selector',
            'hidden': false,
            'all': ['HK-01'],
          },
          'HK-01': <String, dynamic>{'name': 'HK-01', 'type': 'ss'},
          'GLOBAL': global(['Proxy']),
        },
      );
      final fallbackProxies = ProxiesData(
        all: const ['GLOBAL'],
        proxies: {
          'DIRECT': <String, dynamic>{'name': 'DIRECT', 'type': 'Direct'},
          'GLOBAL': global(['DIRECT']),
        },
      );
      var rejecting = false;
      var coreProxies = profileProxies;
      when(
        () => core.getProfileBase(any()),
      ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
      when(() => core.getExternalProviders()).thenAnswer((_) async => []);
      when(() => core.getProxies()).thenAnswer((_) async => coreProxies);
      when(() => core.setupConfig(any())).thenAnswer((_) async {
        if (rejecting) {
          coreProxies = fallbackProxies;
          throw const CoreMethodException(
            code: 'config_rejected',
            message: 'invalid hosts',
          );
        }
        coreProxies = profileProxies;
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      List<String> shownGroups() => [
        for (final group in scoped.read(currentGroupsStateProvider).value)
          group.name,
      ];
      void setHosts(Map<String, String> hosts) {
        scoped
            .read(patchClashConfigProvider.notifier)
            .update((state) => state.copyWith(hosts: hosts));
      }

      final originalHosts = scoped.read(patchClashConfigProvider).hosts;
      expect(await setupAction.applyProfile(force: true), isTrue);
      expect(shownGroups(), ['Proxy']);

      rejecting = true;
      setHosts({'example.com': 'not-an-address'});
      expect(await setupAction.applyProfile(), isFalse);
      expect(shownGroups(), isEmpty);

      rejecting = false;
      setHosts(originalHosts);
      expect(await setupAction.applyProfile(), isTrue);
      verify(() => core.setupConfig(any())).called(3);
      expect(shownGroups(), ['Proxy']);
    });

    for (final outcome in [
      'accepted',
      'rejected',
      'refreshed',
      'providers',
      'retained',
      'reattached',
    ]) {
      test(
        'a late $outcome setup cannot publish groups for another profile version',
        () async {
          final a = Profile.normal(label: 'A').copyWith(id: 801);
          final b = Profile.normal(label: 'B').copyWith(id: 802);
          final core = _MockCoreHandlerInterface();
          final started = Completer<void>();
          final finish = Completer<void>();
          final providers = Completer<List<ExternalProvider>>();
          final fetching = Completer<void>();
          when(
            () => core.getProfileBase(any()),
          ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'a'));
          when(() => core.setupConfig(any())).thenAnswer((_) {
            started.complete();
            return finish.future;
          });
          when(() => core.getExternalProviders()).thenAnswer((_) async {
            if (outcome != 'providers') return [];
            fetching.complete();
            return providers.future;
          });
          when(() => core.getProxies()).thenAnswer(
            (_) async => const ProxiesData(
              all: ['Old-A', 'GLOBAL'],
              proxies: {
                'Old-A': <String, dynamic>{
                  'name': 'Old-A',
                  'type': 'Selector',
                  'hidden': false,
                  'all': ['A-01'],
                },
                'A-01': <String, dynamic>{'name': 'A-01', 'type': 'ss'},
                'DIRECT': <String, dynamic>{'name': 'DIRECT', 'type': 'Direct'},
                'GLOBAL': <String, dynamic>{
                  'name': 'GLOBAL',
                  'type': 'Selector',
                  'hidden': true,
                  'all': ['DIRECT', 'Old-A'],
                },
              },
            ),
          );
          final scoped = ProviderContainer(
            overrides: [
              profilesProvider.overrideWith(() => TestProfiles([a, b])),
              currentProfileIdProvider.overrideWithBuild((_, _) => a.id),
              profilesActionProvider.overrideWith(_PausedDownload.new),
              setupStateProvider.overrideWith(
                (_, id) => nullProfileSetupState.copyWith(profileId: id),
              ),
              coreHandlerProvider.overrideWithValue(
                CoreController.scoped(core),
              ),
              setupActionProvider.overrideWith(SetupAction.new),
            ],
          );
          addTearDown(scoped.dispose);
          scoped.listen(currentProfileIdProvider, (_, _) {});
          scoped.listen(patchClashConfigProvider, (_, _) {});
          scoped.listen(profilesProvider, (_, _) {});
          scoped.listen(groupsProvider, (_, _) {});
          scoped.read(patchClashConfigProvider.notifier).value =
              const PatchClashConfig(mode: Mode.global);
          final action = scoped.read(setupActionProvider.notifier);
          if (outcome == 'reattached') {
            scoped.read(currentProfileIdProvider.notifier).value = b.id;
            when(() => core.isInit).thenAnswer((_) async => true);
            await scoped.read(coreActionProvider.notifier).initCore();
            await scoped.read(proxiesActionProvider.notifier).updateGroups();
            expect(scoped.read(currentProfileProvider)!.selectedMap, isEmpty);
            expect(scoped.read(groupsProvider), isEmpty);
            verifyNever(() => core.getExternalProviders());
            verifyNever(() => core.getProxies());
            return;
          }
          final applied = action.applyProfile(force: true);
          await started.future;
          if (outcome == 'providers') {
            finish.complete();
            await fetching.future;
            scoped.read(currentProfileIdProvider.notifier).value = b.id;
            providers.complete([
              ExternalProvider(
                name: 'Old-A',
                type: 'Proxy',
                count: 1,
                vehicleType: 'HTTP',
                updateAt: DateTime.utc(2026),
              ),
            ]);
            expect(await applied, isFalse);
            expect(scoped.read(providersProvider), isEmpty);
            expect(scoped.read(currentProfileProvider)!.selectedMap, isEmpty);
            return;
          }
          if (outcome == 'refreshed') {
            scoped
                .read(profilesProvider.notifier)
                .put(a.copyWith(lastUpdateDate: DateTime.utc(2026)));
          } else if (outcome != 'retained') {
            scoped.read(currentProfileIdProvider.notifier).value = b.id;
          }
          // config_rejected also means the previous graph is still running
          // when this was a replacement rather than the first Core setup.
          if (outcome == 'rejected' || outcome == 'retained') {
            finish.completeError(
              const CoreMethodException(
                code: 'config_rejected',
                message: 'rejected A',
              ),
            );
          } else {
            finish.complete();
          }
          final result = await applied;
          // A delayed health check or opening Nodes can ask for another
          // snapshot even after the outdated setup callback was discarded.
          await scoped.read(proxiesActionProvider.notifier).updateGroups();
          expect(scoped.read(currentProfileProvider)!.selectedMap, isEmpty);
          expect(scoped.read(groupsProvider), isEmpty);
          expect(result, isFalse);
          expect(globalState.lastConfigMd5, isNull);
          if (outcome == 'retained') {
            expect(globalState.lastConfigCounts, (
              groups: 0,
              proxies: 0,
              rules: 0,
            ));
          } else {
            expect(globalState.lastConfigCounts, isNull);
          }
          verifyNever(() => core.getProxies());
          verifyNever(() => core.getExternalProviders());
        },
      );
    }

    test(
      'a timestamp read back from storage does not cancel setup, but a new source or file must apply before connecting',
      () async {
        final time = DateTime.utc(2026, 1, 1, 0, 0, 0, 125);
        final profile = Profile.normal(
          label: 'A',
          url: 'https://example.invalid/a',
        ).copyWith(lastUpdateDate: time);
        final persisted = profile.copyWith(lastUpdateDate: DateTime.utc(2026));
        final core = _MockCoreHandlerInterface();
        late final ProviderContainer scoped;
        var pushes = 0;
        when(
          () => core.getProfileBase(any()),
        ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
        when(() => core.setupConfig(any())).thenAnswer((_) async {
          if (++pushes == 1) {
            scoped.read(profilesProvider.notifier).put(persisted);
          }
        });
        when(() => core.getExternalProviders()).thenAnswer((_) async => []);
        when(
          () => core.getProxies(),
        ).thenAnswer((_) async => const ProxiesData(all: [], proxies: {}));
        when(() => core.startListener()).thenAnswer((_) async {});
        when(() => core.stopListener()).thenAnswer((_) async {});
        when(() => core.resetTraffic()).thenAnswer((_) async {});
        scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            profilesActionProvider.overrideWith(_PausedDownload.new),
            setupStateProvider.overrideWith(
              (_, id) => nullProfileSetupState.copyWith(profileId: id),
            ),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            commonActionProvider.overrideWith(TestCommonAction.new),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(initProvider.notifier).value = true;
        final action = scoped.read(setupActionProvider.notifier);
        expect(await action.applyProfile(force: true), isTrue);
        expect(await action.setRunning(true), isTrue);
        expect(pushes, 1);
        await action.setRunning(false);
        final moved = persisted.copyWith(url: 'https://example.invalid/b');
        for (final next in [moved, moved.copyWith(lastUpdateDate: time)]) {
          clearInteractions(core);
          scoped.read(profilesProvider.notifier).put(next);
          expect(await action.setRunning(true), isTrue);
          verifyInOrder([
            () => core.setupConfig(any()),
            () => core.startListener(),
          ]);
          await action.setRunning(false);
        }
      },
    );

    test('switching during profile compilation cancels the old push', () async {
      final a = Profile.normal(label: 'A');
      final b = Profile.normal(label: 'B');
      final core = _MockCoreHandlerInterface();
      final started = Completer<void>();
      final read = Completer<ProfileBase>();
      when(() => core.getProfileBase(any())).thenAnswer((_) {
        started.complete();
        return read.future;
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([a, b])),
          currentProfileIdProvider.overrideWithBuild((_, _) => a.id),
          profilesActionProvider.overrideWith(_PausedDownload.new),
          setupStateProvider.overrideWith(
            (_, id) => nullProfileSetupState.copyWith(profileId: id),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      scoped.listen(currentProfileIdProvider, (_, _) {});
      final action = scoped.read(setupActionProvider.notifier);
      final applied = action.applyProfile(force: true);
      await started.future;
      scoped.read(currentProfileIdProvider.notifier).value = b.id;
      read.complete(const ProfileBase(config: {}, digest: 'v1'));
      expect(await applied, isFalse);
      verifyNever(() => core.setupConfig(any()));
    });

    for (final scenario in ['once', 'repeatedly', 'after switching']) {
      test(
        'a profile replaced $scenario during apply rebuilds at most once',
        () async {
          final a = Profile.normal(label: 'A');
          final b = Profile.normal(label: 'B');
          final core = _MockCoreHandlerInterface();
          var reads = 0;
          final pushed = <String?>[];
          var preloads = 0;
          late final ProviderContainer scoped;
          when(() => core.getProfileBase(any())).thenAnswer((_) async {
            reads++;
            return ProfileBase(
              config: const {},
              digest: 'v$reads',
              proxies: reads,
            );
          });
          when(() => core.setupConfig(any())).thenAnswer((call) async {
            final params = call.positionalArguments.single as SetupParams;
            pushed.add(params.base!.digest);
            if (scenario == 'after switching') {
              scoped.read(currentProfileIdProvider.notifier).value = b.id;
            }
            if (scenario != 'once' || pushed.length == 1) {
              throw const CoreMethodException(
                code: 'profile_changed',
                message: 'profile changed while preparing configuration',
              );
            }
          });
          scoped = ProviderContainer(
            overrides: [
              profilesProvider.overrideWith(() => TestProfiles([a, b])),
              currentProfileIdProvider.overrideWithBuild((_, _) => a.id),
              profilesActionProvider.overrideWith(_PausedDownload.new),
              setupStateProvider.overrideWith(
                (_, id) => nullProfileSetupState.copyWith(profileId: id),
              ),
              coreHandlerProvider.overrideWithValue(
                CoreController.scoped(core),
              ),
              setupActionProvider.overrideWith(SetupAction.new),
            ],
          );
          addTearDown(scoped.dispose);
          scoped.listen(currentProfileIdProvider, (_, _) {});
          addTearDown(() => globalState.lastConfigCounts = null);
          final action = scoped.read(setupActionProvider.notifier);
          final applied = await action.applyProfile(
            force: true,
            preloadInvoke: scenario == 'repeatedly'
                ? null
                : () async {
                    preloads++;
                  },
          );
          expect(applied, scenario == 'once');
          expect(pushed, scenario == 'after switching' ? ['v1'] : ['v1', 'v2']);
          expect(preloads, scenario == 'repeatedly' ? 0 : 1);
          expect(globalState.lastConfigCounts?.proxies, applied ? 2 : null);
          if (applied) {
            expect(await action.applyProfile(), isTrue);
            expect(pushed.last, 'v3');
          }
        },
      );
    }

    test('custom exits of a merged profile read its outbounds once per '
        'profile file', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      var digest = 'd1';
      var namesDigest = 'd1';
      when(() => core.getProfileBase(any())).thenAnswer(
        (_) async => ProfileBase(
          config: const {},
          digest: digest,
          matchRules: const ['MATCH,Final'],
        ),
      );
      when(() => core.getProfileOutbounds(any())).thenAnswer(
        (_) async => {
          'digest': namesDigest,
          'proxies': [
            {'name': 'HK', 'type': 'ss'},
          ],
          'proxy-groups': [
            {'name': 'Final', 'type': 'select'},
          ],
        },
      );
      final pushed = <SetupParams>[];
      when(() => core.setupConfig(any())).thenAnswer((invocation) async {
        pushed.add(invocation.positionalArguments.single as SetupParams);
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) => nullProfileSetupState.copyWith(
              profileId: profileId,
              addedRules: const [
                Rule(
                  ruleAction: RuleAction.DOMAIN,
                  content: 'a.example',
                  ruleTarget: 'Media',
                  customExit: true,
                ),
                Rule(
                  ruleAction: RuleAction.DOMAIN,
                  content: 'b.example',
                  ruleTarget: 'AI',
                  customExit: true,
                ),
              ],
              exitTargets: const {'AI': 'HK', 'Media': 'Gone'},
            ),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      addTearDown(() => globalState.lastConfigCounts = null);

      expect(await setupAction.applyProfile(force: true), isTrue);
      final overlay = loadYaml(pushed.last.base!.overlay) as YamlMap;
      expect(overlay['rules'], [
        'DOMAIN,a.example,Final',
        'DOMAIN,b.example,HK',
      ]);
      await setupAction.applyProfile(force: true);
      verify(() => core.getProfileOutbounds(any())).called(1);

      digest = 'd2';
      namesDigest = 'd3';
      expect(await setupAction.applyProfile(force: true), isFalse);
      verify(() => core.getProfileOutbounds(any())).called(2);
      expect(pushed, hasLength(2));
      namesDigest = 'd2';
      expect(await setupAction.applyProfile(force: true), isTrue);
      verify(() => core.getProfileOutbounds(any())).called(1);
      expect(pushed.last.base!.digest, 'd2');
    });

    test('a profile file leaves its bulk sections in the Core and records '
        'what the Core was handed', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      var digest = 'first';
      when(() => core.getProfileBase(any())).thenAnswer(
        (_) async => ProfileBase(
          config: const {'mixed-port': 1},
          digest: digest,
          matchRules: const ['MATCH,DIRECT', 'MATCH,Proxy'],
          proxies: 3,
          proxyGroups: 2,
          rules: 5,
        ),
      );
      final pushed = <SetupParams>[];
      when(() => core.setupConfig(any())).thenAnswer((invocation) async {
        pushed.add(invocation.positionalArguments.single as SetupParams);
      });
      when(
        () => core.getProfileOutbounds(any()),
      ).thenAnswer((_) async => const <String, dynamic>{});
      final configFile = File(await appPath.configFilePath);
      await configFile.writeAsString('previous');
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
          setupStateProvider.overrideWith(
            (_, profileId) => nullProfileSetupState.copyWith(
              profileId: profileId,
              addedRules: [
                Rule.parse(
                  'DOMAIN,added.test,MATCH',
                ).copyWith(customExit: true),
              ],
            ),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      final setupAction = scoped.read(setupActionProvider.notifier);
      addTearDown(() => globalState.lastConfigCounts = null);

      expect(await setupAction.applyProfile(force: true), isTrue);

      final base = pushed.single.base!;
      expect(base.digest, 'first');
      expect(base.path, await appPath.getProfilePath(profile.id.toString()));
      final overlay = loadYaml(base.overlay) as YamlMap;
      expect(overlay['rules'], ['DOMAIN,added.test,Proxy']);
      expect(overlay['mixed-port'], isNot(1));
      expect(await configFile.readAsString(), 'previous');
      expect(globalState.lastConfigCounts, (groups: 2, proxies: 3, rules: 6));

      await setupAction.applyProfile();
      expect(pushed, hasLength(1));

      digest = 'second';
      await setupAction.applyProfile();
      expect(pushed, hasLength(2));

      when(() => core.setupConfig(any())).thenAnswer(
        (_) async => throw const CoreMethodException(
          code: 'config_rejected',
          message: 'rejected',
        ),
      );
      digest = 'third';
      expect(await setupAction.applyProfile(), isFalse);
      expect(globalState.lastConfigCounts, (groups: 0, proxies: 0, rules: 0));
    });

    test('the preview rebuilds its overlay if the file changes', () async {
      final profile = Profile.normal(label: 'p');
      final core = _MockCoreHandlerInterface();
      var reads = 0;
      when(() => core.getProfileBase(any())).thenAnswer(
        (_) async => ProfileBase(config: const {}, digest: 'v${++reads}'),
      );
      final built = File(
        join(await appPath.homeDirPath, coreSpillDirectoryName, 'p.yaml'),
      );
      final seen = <String?>[];
      when(() => core.buildProfile(any())).thenAnswer((call) async {
        seen.add((call.positionalArguments.single as SetupBase).digest);
        if (seen.length == 1) {
          throw const CoreMethodException(
            code: 'profile_changed',
            message: 'profile changed while preparing configuration',
          );
        }
        await built.create(recursive: true);
        await built.writeAsString('proxies: []\n');
        return built.path;
      });
      final scoped = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          setupStateProvider.overrideWith(
            (_, profileId) =>
                nullProfileSetupState.copyWith(profileId: profileId),
          ),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final yaml = await scoped
          .read(setupActionProvider.notifier)
          .getProfileWithId(profile.id);

      verifyNever(() => core.readConfig(any()));
      expect(seen, ['v1', 'v2']);
      expect(yaml, 'proxies: []\n');
      expect(built.existsSync(), isFalse);
    });

    test(
      'the extend page reads only the outbounds of a profile file',
      () async {
        final profile = Profile.normal(label: 'p');
        final core = _MockCoreHandlerInterface();
        when(() => core.getProfileOutbounds(any())).thenAnswer(
          (_) async => {
            'proxies': [
              {'name': 'a', 'type': 'ss'},
            ],
            'proxy-groups': [
              {'name': 'g', 'type': 'select'},
            ],
          },
        );
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          ],
        );
        addTearDown(scoped.dispose);

        final config = await scoped.read(
          clashConfigProvider(profile.id).future,
        );

        verifyNever(() => core.readConfig(any()));
        expect(
          {
            for (final proxy in config.proxies) proxy.name: proxy.type,
            for (final group in config.proxyGroups) group.name: group.type,
          },
          {'a': 'ss', 'g': GroupType.Selector},
        );
      },
    );

    test(
      'a start applies the profile again only once its inputs changed',
      () async {
        final profile = Profile.normal(label: 'p');
        final core = _MockCoreHandlerInterface();
        when(
          () => core.getProfileBase(any()),
        ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        when(() => core.startListener()).thenAnswer((_) async {});
        when(() => core.stopListener()).thenAnswer((_) async {});
        when(() => core.resetTraffic()).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            commonActionProvider.overrideWith(TestCommonAction.new),
            setupActionProvider.overrideWith(_UnflooredDebounceSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        scoped.read(initProvider.notifier).value = true;
        final setupAction = scoped.read(setupActionProvider.notifier);
        await setupAction.applyProfile(force: true);
        verify(() => core.setupConfig(any())).called(1);

        await setupAction.setRunning(true);
        await Future<void>.delayed(const Duration(milliseconds: 800));
        verifyNever(() => core.setupConfig(any()));

        await setupAction.setRunning(false);
        scoped.read(patchClashConfigProvider.notifier).value = scoped
            .read(patchClashConfigProvider)
            .copyWith(testUrl: 'https://example.com/204');
        await setupAction.setRunning(true);
        await Future<void>.delayed(const Duration(milliseconds: 800));
        verify(() => core.setupConfig(any())).called(1);
        await setupAction.setRunning(false);
      },
    );

    test(
      'a connect after a rejected startup config pushes it again and fails '
      'without opening the listeners while the Core still rejects it',
      () async {
        final profile = Profile.normal(label: 'p');
        final core = _MockCoreHandlerInterface();
        var rejecting = true;
        when(
          () => core.getProfileBase(any()),
        ).thenAnswer((_) async => const ProfileBase(config: {}, digest: 'd'));
        when(() => core.getExternalProviders()).thenAnswer((_) async => []);
        when(
          () => core.getProxies(),
        ).thenAnswer((_) async => const ProxiesData(all: [], proxies: {}));
        when(() => core.setupConfig(any())).thenAnswer((_) async {
          if (rejecting) {
            throw const CoreMethodException(
              code: 'config_rejected',
              message: 'invalid hosts',
            );
          }
        });
        when(() => core.startListener()).thenAnswer((_) async {});
        when(() => core.stopListener()).thenAnswer((_) async {});
        when(() => core.resetTraffic()).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(() => TestProfiles([profile])),
            currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
            setupStateProvider.overrideWith(
              (_, profileId) =>
                  nullProfileSetupState.copyWith(profileId: profileId),
            ),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            commonActionProvider.overrideWith(TestCommonAction.new),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        final setupAction = scoped.read(setupActionProvider.notifier);

        expect(await setupAction.setRunning(true, initialize: true), isFalse);
        expect(scoped.read(isStartProvider), isFalse);
        scoped.read(initProvider.notifier).value = true;
        clearInteractions(core);

        await expectLater(
          setupAction.setRunning(true),
          throwsA(
            isA<MessageException>().having(
              (error) => error.message,
              'message',
              'invalid hosts',
            ),
          ),
        );
        verify(() => core.setupConfig(any())).called(1);
        verifyNever(() => core.startListener());
        expect(scoped.read(isStartProvider), isFalse);

        rejecting = false;
        expect(await setupAction.setRunning(true), isTrue);
        verify(() => core.setupConfig(any())).called(1);
        verify(() => core.startListener()).called(1);
        await setupAction.setRunning(false);
      },
    );

    test('a custom profile declares only the proxies and providers it names, '
        'without a profile file', () async {
      final profile = Profile.custom(label: 'p');
      final core = _MockCoreHandlerInterface();
      const appProxy = CustomProxy(
        id: 11,
        definition: {'name': 'mine', 'type': 'socks5', 'server': '::1'},
      );
      const unusedProxy = CustomProxy(
        id: 15,
        definition: {'name': 'spare', 'type': 'socks5', 'server': '::1'},
      );
      const appRule = ClashProvider(
        id: 12,
        label: 'appRules',
        url: 'https://example.com/r.yaml',
        behavior: RuleProviderBehavior.domain,
        format: RuleProviderFormat.yaml,
      );
      final compiled = File(await appRule.compiledPath)
        ..createSync(recursive: true);
      addTearDown(compiled.deleteSync);
      const unusedRule = ClashProvider(
        id: 13,
        label: 'unused',
        url: 'https://example.com/u.yaml',
      );
      const localRule = ClashProvider(
        id: 14,
        label: 'localRules',
        behavior: RuleProviderBehavior.classical,
        format: RuleProviderFormat.yaml,
      );
      const nestedRule = ClashProvider(
        id: 16,
        label: 'nestedRules',
        behavior: RuleProviderBehavior.classical,
        format: RuleProviderFormat.yaml,
      );
      final setupState = nullProfileSetupState.copyWith(
        profileId: profile.id,
        profileType: ProfileType.custom,
        proxyGroups: [
          const ProxyGroup(
            id: 1,
            name: 'g',
            type: GroupType.Selector,
            proxies: ['mine'],
            use: ['sub'],
          ),
        ],
        rules: [
          Rule.parse('RULE-SET,appRules,DIRECT', id: 2),
          Rule.parse('RULE-SET,localRules,DIRECT', id: 3),
          Rule.parse(
            'AND,((RULE-SET,nestedRules),(NETWORK,UDP)),REJECT',
            id: 4,
          ),
        ],
        clashProviders: const [appRule, unusedRule, localRule, nestedRule],
        profileProviders: const {'sub': 42},
        appProxies: const [appProxy, unusedProxy],
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await scoped
          .read(setupActionProvider.notifier)
          .getProfile(
            setupState: setupState,
            patchConfig: const PatchClashConfig(),
          );
      final config = loadYaml(res.yaml) as YamlMap;
      final proxyProviders = config['proxy-providers'] as YamlMap;

      verifyNever(() => core.readConfig(any()));
      expect(proxyProviders.keys, {'sub'});
      expect((config['proxies'] as YamlList).single['name'], 'mine');
      expect(proxyProviders['sub']['type'], 'file');
      expect(proxyProviders['sub']['path'], await appPath.getProfilePath('42'));
      expect((config['proxy-groups'] as YamlList).single['name'], 'g');
      expect(config['rules'], [
        'RULE-SET,appRules,DIRECT',
        'RULE-SET,localRules,DIRECT',
        'AND,((RULE-SET,nestedRules),(NETWORK,UDP)),REJECT',
      ]);
      expect(config['rule-providers'].containsKey('nestedRules'), isTrue);
      final remote = config['rule-providers']['appRules'] as YamlMap;
      expect(remote['type'], 'file');
      expect(remote.containsKey('url'), isFalse);
      expect(remote['behavior'], 'domain');
      expect(remote['format'], 'mrs');
      expect(remote['path'], compiled.path);
      expect(config['rule-providers'].containsKey('unused'), isFalse);
      final local = config['rule-providers']['localRules'] as YamlMap;
      expect(local['type'], 'file');
      expect(local.containsKey('url'), isFalse);
      expect(
        local['path'],
        await appPath.getProviderCachePath(localRule.fileName),
      );
    });

    test('a provider a custom profile names carries its options', () async {
      final profile = Profile.custom(label: 'p');
      final core = _MockCoreHandlerInterface();
      final setupState = nullProfileSetupState.copyWith(
        profileId: profile.id,
        profileType: ProfileType.custom,
        proxyGroups: [
          const ProxyGroup(
            id: 1,
            name: 'g',
            type: GroupType.Selector,
            use: ['sub', 'plain'],
          ),
        ],
        profileProviders: const {'sub': 42, 'plain': 43},
        overrides: const ProfileOverrides(
          proxyProviders: {
            'sub': ProxyProviderOptions(
              healthCheck: ProviderHealthCheck(interval: 600),
              filter: 'HK',
              excludeFilter: 'expire',
            ),
          },
        ),
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await scoped
          .read(setupActionProvider.notifier)
          .getProfile(
            setupState: setupState,
            patchConfig: const PatchClashConfig(),
          );
      final providers = (loadYaml(res.yaml) as YamlMap)['proxy-providers'];

      expect(providers['sub']['filter'], 'HK');
      expect(providers['sub']['exclude-filter'], 'expire');
      expect(providers['sub']['health-check'], {
        'enable': true,
        'url': defaultTestUrl,
        'interval': 600,
      });
      expect(providers['sub']['type'], 'file');
      expect((providers['plain'] as YamlMap).keys, {'type', 'path'});
    });

    test('a custom profile group taking in every proxy or provider declares '
        'none the profile does not name', () async {
      final profile = Profile.custom(label: 'p');
      final core = _MockCoreHandlerInterface();
      final setupState = nullProfileSetupState.copyWith(
        profileId: profile.id,
        profileType: ProfileType.custom,
        proxyGroups: [
          const ProxyGroup(
            id: 1,
            name: 'g',
            type: GroupType.Selector,
            filter: 'HK',
            includeAllProxies: true,
            includeAllProviders: true,
          ),
          const ProxyGroup(
            id: 2,
            name: 'h',
            type: GroupType.Selector,
            proxies: ['mine'],
            use: ['sub'],
          ),
        ],
        profileProviders: const {'sub': 42, 'plain': 43},
        appProxies: const [
          CustomProxy(id: 11, definition: {'name': 'mine', 'type': 'direct'}),
          CustomProxy(id: 15, definition: {'name': 'spare', 'type': 'direct'}),
        ],
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await scoped
          .read(setupActionProvider.notifier)
          .getProfile(
            setupState: setupState,
            patchConfig: const PatchClashConfig(),
          );
      final config = loadYaml(res.yaml) as YamlMap;

      expect((config['proxy-providers'] as YamlMap).keys, {'sub'});
      expect([for (final proxy in config['proxies']) proxy['name']], ['mine']);
      final group = (config['proxy-groups'] as YamlList).first as YamlMap;
      expect(group['include-all-proxies'], isTrue);
      expect(group['include-all-providers'], isTrue);
    });

    test('without a profile the Core still opens the mixed port the Android '
        'VPN advertises as its HTTP proxy', () async {
      final core = _MockCoreHandlerInterface();
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await scoped
          .read(setupActionProvider.notifier)
          .getProfile(
            setupState: nullProfileSetupState,
            patchConfig: const PatchClashConfig(mixedPort: 7899),
          );
      final config = loadYaml(res.yaml) as YamlMap;

      verifyNever(() => core.readConfig(any()));
      expect(config['mixed-port'], 7899);
      expect(config['skip-auth-prefixes'], isEmpty);
      expect(res.md5, isNotEmpty);
    });

    test('only a subscription profile runs its script extension', () async {
      final engine = scriptEvaluator;
      addTearDown(() => scriptEvaluator = engine);
      final evaluated = <String>[];
      scriptEvaluator =
          ({required String script, required String config}) async {
            evaluated.add(script);
            return config;
          };
      final script = await Script(
        id: 77,
        label: 'script',
        lastUpdateTime: DateTime(2026),
      ).save('const main = (config) => config;');
      final core = _MockCoreHandlerInterface();
      when(() => core.readConfig(any())).thenAnswer((_) async => {});
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);
      Future<void> build(ProfileType type) => scoped
          .read(setupActionProvider.notifier)
          .getProfile(
            setupState: nullProfileSetupState.copyWith(
              profileId: 5,
              profileType: type,
              script: script,
            ),
            patchConfig: const PatchClashConfig(),
          );

      await build(ProfileType.custom);
      expect(evaluated, isEmpty);
      verifyNever(() => core.readConfig(any()));

      await build(ProfileType.file);
      expect(evaluated, hasLength(1));
      verify(() => core.readConfig(any())).called(1);
    });

    test('puts the added rules ahead of what the script returns', () async {
      final engine = scriptEvaluator;
      addTearDown(() => scriptEvaluator = engine);
      scriptEvaluator =
          ({required String script, required String config}) async =>
              json.encode({
                'rules': ['DOMAIN,script.com,DIRECT', 'MATCH,FromScript'],
              });
      final script = await Script(
        id: 78,
        label: 'script',
        lastUpdateTime: DateTime(2026),
      ).save('const main = (config) => config;');
      final core = _MockCoreHandlerInterface();
      when(() => core.readConfig(any())).thenAnswer(
        (_) async => {
          'rules': ['MATCH,FromProfile'],
        },
      );
      final scoped = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(SetupAction.new),
        ],
      );
      addTearDown(scoped.dispose);

      final res = await scoped
          .read(setupActionProvider.notifier)
          .getProfile(
            setupState: nullProfileSetupState.copyWith(
              profileId: 5,
              script: script,
              addedRules: [
                Rule.parse('DOMAIN,added.com,REJECT', id: 1),
                Rule.parse(
                  'DOMAIN,placeholder.com,MATCH',
                  id: 2,
                ).copyWith(customExit: true),
              ],
            ),
            patchConfig: const PatchClashConfig(),
          );

      expect((loadYaml(res.yaml) as YamlMap)['rules'], [
        'DOMAIN,added.com,REJECT',
        'DOMAIN,placeholder.com,FromScript',
        'DOMAIN,script.com,DIRECT',
        'MATCH,FromScript',
      ]);
    });

    test(
      'a rejected setupConfig without a handoff reports failure, not success',
      () async {
        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenThrow(StateError('rejected'));
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(SetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);

        final succeeded = await scoped
            .read(setupActionProvider.notifier)
            .applyProfile(force: true);

        expect(succeeded, isFalse);
        verify(() => core.setupConfig(any())).called(1);
      },
    );

    test(
      'a listener handoff failure during initialize rolls back running',
      () async {
        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenAnswer((_) async {});
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(
              _ListenerHandoffFailureSetupAction.new,
            ),
          ],
        );
        addTearDown(scoped.dispose);
        final handoffAction =
            scoped.read(setupActionProvider.notifier)
                as _ListenerHandoffFailureSetupAction;

        await handoffAction.setRunning(true, initialize: true);

        expect(handoffAction.coreRunningCalls, [true, false]);
        expect(scoped.read(runTimeProvider), isNull);
        verify(() => core.setupConfig(any())).called(1);
      },
    );

    test(
      'a non-empty setupConfig message during initialize rolls back running',
      () async {
        final core = _MockCoreHandlerInterface();
        when(() => core.setupConfig(any())).thenAnswer(
          (_) async => throw const CoreMethodException(
            code: 'config_rejected',
            message: 'config rejected',
          ),
        );
        final scoped = ProviderContainer(
          overrides: [
            currentProfileProvider.overrideWithValue(null),
            setupStateProvider.overrideWith((_, _) => nullProfileSetupState),
            coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
            setupActionProvider.overrideWith(_MessageFailureSetupAction.new),
          ],
        );
        addTearDown(scoped.dispose);
        final messageAction =
            scoped.read(setupActionProvider.notifier)
                as _MessageFailureSetupAction;

        await messageAction.setRunning(true, initialize: true);

        expect(messageAction.coreRunningCalls, [true, false]);
        expect(scoped.read(runTimeProvider), isNull);
        verify(() => core.setupConfig(any())).called(1);
      },
    );
  });
}
