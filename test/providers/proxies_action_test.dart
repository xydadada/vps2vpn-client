import 'dart:async';

import 'package:drift/native.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/database/database.dart' as db;
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/providers/route_state.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/test_profiles.dart';

class MockCoreHandlerInterface extends Mock implements CoreHandlerInterface {}

const _testUrl = 'http://delay.test';

Group _group(String name, List<Proxy> all) =>
    Group(type: GroupType.Selector, name: name, all: all);

const _proxy = Proxy(name: 'HK-01', type: 'ss');

Profile _selectedProfile(String proxyName) => Profile(
  id: 1,
  autoUpdateDuration: Duration.zero,
  selectedMap: {'Proxy': proxyName},
);

final _delayKey = delayTestKey(_testUrl, 'HK-01');

TestDelayParams _delayTest(String testUrl, [String? proxyName]) {
  var matcher = isA<TestDelayParams>().having(
    (params) => params.testUrl,
    'testUrl',
    testUrl,
  );
  if (proxyName != null) {
    matcher = matcher.having(
      (params) => params.proxyName,
      'proxyName',
      proxyName,
    );
  }
  return any(that: matcher);
}

ProviderContainer _delayContainer(ProviderContainer Function() build) {
  final container = build();
  container.read(patchClashConfigProvider.notifier).value =
      const PatchClashConfig(testUrl: _testUrl);
  return container;
}

ExternalProvider _provider(String name, {int count = 1}) => ExternalProvider(
  name: name,
  type: 'Proxy',
  count: count,
  vehicleType: 'HTTP',
  updateAt: DateTime.utc(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockCoreHandlerInterface core;

  setUpAll(() async {
    registerFallbackValue(
      const ChangeProxyParams(groupName: 'G', proxyName: 'P'),
    );
    registerFallbackValue(
      const TestDelayParams(proxyName: 'P', testUrl: 'U', timeout: 0),
    );
    core = MockCoreHandlerInterface();
    loadAppLocalizations(const Locale('en'));
  });

  setUp(() => reset(core));

  ProviderContainer buildContainer({Profile? profile}) {
    final container = ProviderContainer(
      overrides: [
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        profilesProvider.overrideWith(() => TestProfiles([?profile])),
        currentProfileIdProvider.overrideWithBuild((_, _) => profile?.id),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  ProxiesAction actionOf(ProviderContainer container) =>
      container.read(proxiesActionProvider.notifier);

  ProviderContainer runningContainer() {
    final container = buildContainer();
    container.read(initProvider.notifier).value = true;
    container.read(runTimeProvider.notifier).value = 1;
    return container;
  }

  group('ensureGlobalOutbound', () {
    String? pick({
      String? saved,
      bool includeMain = true,
      bool hidden = false,
    }) {
      final profile = _selectedProfile(
        'HK-00',
      ).copyWith(selectedMap: {'GLOBAL': ?saved});
      final container = buildContainer(profile: profile);
      container.read(patchClashConfigProvider.notifier).value =
          const PatchClashConfig(mode: Mode.global);
      container.read(groupsProvider.notifier).value = [
        _group('GLOBAL', [
          const Proxy(name: 'DIRECT', type: 'Direct'),
          const Proxy(name: 'Special', type: 'Selector'),
          if (includeMain) const Proxy(name: 'Main', type: 'Selector'),
        ]).copyWith(hidden: true, now: 'DIRECT'),
        _group('Special', const [_proxy]),
        _group('Main', const [
          Proxy(name: vpsSmartGroupName, type: 'URLTest'),
          _proxy,
        ]).copyWith(hidden: hidden),
      ];
      actionOf(container).ensureGlobalOutbound();
      return container.read(profilesProvider).single.selectedMap['GLOBAL'];
    }

    test('changing mode ignores groups left by another subscription', () {
      final profile = _selectedProfile('HK-00');
      final container = buildContainer(profile: profile);
      container.read(patchClashConfigProvider.notifier).value =
          const PatchClashConfig(mode: Mode.global);
      container.read(groupsProvider.notifier).value = ProfileGroups(
        groupProfileKey(profile.copyWith(id: 2)),
        [
          _group('GLOBAL', const [Proxy(name: 'Old', type: 'Selector')]),
          _group('Old', const [_proxy]),
        ],
      );
      actionOf(container).ensureGlobalOutbound();
      expect(
        container.read(profilesProvider).single.selectedMap['GLOBAL'],
        isNull,
      );
    });

    test('prefers the smart selector over earlier special-purpose groups', () {
      expect(pick(), 'Main');
    });

    test('only picks visible members and keeps explicit choices', () {
      expect(pick(includeMain: false), 'Special');
      expect(pick(hidden: true), 'Special');
      expect(pick(saved: 'DIRECT'), 'DIRECT');
      expect(pick(saved: 'Special'), 'Special');
    });
  });

  group('updateGroups', () {
    ProxiesData result(String name) => ProxiesData(
      all: [name],
      proxies: {
        name: <String, dynamic>{
          'name': name,
          'type': 'Selector',
          'now': 'HK-01',
          'all': ['HK-01'],
        },
        'HK-01': <String, dynamic>{'name': 'HK-01', 'type': 'ss'},
      },
    );

    test('a snapshot survives the timestamp losing its microseconds', () async {
      final refreshed = _selectedProfile(
        'HK-01',
      ).copyWith(lastUpdateDate: DateTime(2026, 12, 22, 8, 0, 5, 321, 654));
      final container = buildContainer(profile: refreshed);
      final pending = Completer<ProxiesData>();
      when(core.getProxies).thenAnswer((_) => pending.future);

      final update = actionOf(container).updateGroups();
      await pumpEventQueue();
      final stored = refreshed.copyWith(
        lastUpdateDate: DateTime(2026, 12, 22, 8, 0, 5),
      );
      container.read(profilesProvider.notifier).put(stored);
      pending.complete(result('Fresh'));
      await update;

      final groups = container.read(groupsProvider) as ProfileGroups;
      expect(groups.map((group) => group.name), contains('Fresh'));
      expect(groups.profile, groupProfileKey(stored));
    });

    test(
      'provider churn keeps only the latest set of measured nodes',
      () async {
        final container = buildContainer();
        final action = actionOf(container);
        final cache = container.read(delayDataSourceProvider.notifier);
        var epoch = 0;
        when(core.getProxies).thenAnswer((_) async {
          final names = List.generate(50, (i) => 'node-$epoch-$i');
          return ProxiesData(
            all: ['Selector'],
            proxies: {
              'Selector': <String, dynamic>{
                'name': 'Selector',
                'type': 'Selector',
                'all': names,
              },
              for (final name in names)
                name: <String, dynamic>{'name': name, 'type': 'ss'},
            },
          );
        });

        for (epoch = 1; epoch <= 10; epoch++) {
          cache.setDelays([
            for (var i = 0; i < 50; i++)
              Delay(name: 'node-$epoch-$i', url: _testUrl, value: i),
          ]);
          await action.updateGroups();
          expect(container.read(delayDataSourceProvider)[_testUrl], {
            for (var i = 0; i < 50; i++) 'node-$epoch-$i': i,
          });
        }
      },
    );

    test('keeps group and unlisted node samples across test URLs', () async {
      final data = result('Hidden');
      when(core.getProxies).thenAnswer(
        (_) async => data.copyWith(
          proxies: {
            ...data.proxies,
            'Unlisted': <String, dynamic>{'name': 'Unlisted', 'type': 'ss'},
          },
        ),
      );
      final container = buildContainer();
      final action = actionOf(container);
      container.read(delayDataSourceProvider.notifier).setDelays([
        const Delay(name: 'Hidden', url: _testUrl, value: -1),
        const Delay(name: 'Unlisted', url: _testUrl, value: 10),
        const Delay(name: 'HK-01', url: 'https://other.test', value: 20),
        const Delay(name: 'Gone', url: 'https://old.test', value: 40),
      ]);
      final flushed = Completer<void>();
      container.listen(delayDataSourceProvider, (_, next) {
        if (!flushed.isCompleted && next[_testUrl]?['HK-01'] == 30) {
          flushed.complete();
        }
      });
      action.setDelay(const Delay(name: 'Gone', url: _testUrl, value: 50));
      action.setDelay(const Delay(name: 'HK-01', url: _testUrl, value: 30));

      await action.updateGroups();
      await flushed.future;

      expect(container.read(delayDataSourceProvider), {
        _testUrl: {'Hidden': -1, 'Unlisted': 10, 'HK-01': 30},
        'https://other.test': {'HK-01': 20},
      });
    });

    test(
      'a probe finishing after retirement cannot restore its sample',
      () async {
        final release = Completer<Delay>();
        final started = Completer<void>();
        when(() => core.testDelay(_delayTest(_testUrl, 'Gone'))).thenAnswer((
          _,
        ) {
          started.complete();
          return release.future;
        });
        when(core.getProxies).thenAnswer((_) async => result('New'));
        final container = _delayContainer(buildContainer);
        final action = actionOf(container);
        final probe = action.proxyDelayTest(
          const Proxy(name: 'Gone', type: 'ss'),
        );
        await started.future;
        await action.updateGroups();
        action.setDelay(const Delay(name: 'Gone', url: _testUrl, value: 40));
        release.complete(const Delay(name: 'Gone', url: _testUrl, value: 40));
        await probe;

        expect(container.read(delayDataSourceProvider), isEmpty);
        expect(container.read(pendingDelayTestsProvider), isEmpty);
      },
    );

    test('late events respect the last accepted snapshot', () async {
      when(core.getProxies).thenAnswer((_) async => result('New'));
      final container = buildContainer();
      final action = actionOf(container);
      await action.updateGroups();
      final flushed = Completer<void>();
      container.listen(delayDataSourceProvider, (_, next) {
        if (next[_testUrl]?['HK-01'] == 16) flushed.complete();
      });
      action.setDelay(const Delay(name: 'Gone', url: _testUrl, value: -1));
      action.setDelay(const Delay(name: 'HK-01', url: _testUrl, value: 16));
      await flushed.future;
      expect(container.read(delayDataSourceProvider)[_testUrl], {'HK-01': 16});
    });

    test('a retired probe cannot overwrite a rejoined name', () async {
      final started = Completer<void>();
      final old = Completer<Delay>();
      const proxy = Proxy(name: 'HK-01', type: 'ss');
      const fresh = Delay(name: 'HK-01', url: _testUrl, value: 16);
      const stale = Delay(name: 'HK-01', url: _testUrl, value: -1);
      when(() => core.testDelay(any())).thenAnswer((_) {
        if (started.isCompleted) return Future.value(fresh);
        started.complete();
        return old.future;
      });
      var data = result('New');
      when(core.getProxies).thenAnswer((_) async => data);
      final container = _delayContainer(buildContainer);
      final action = actionOf(container);
      await action.updateGroups();
      final probe = action.proxyDelayTest(proxy, _testUrl);
      await started.future;
      data = result('Other').copyWith(
        proxies: {
          'Other': <String, dynamic>{
            'name': 'Other',
            'type': 'Selector',
            'all': ['Live'],
          },
          'Live': <String, dynamic>{'name': 'Live', 'type': 'ss'},
        },
      );
      await action.updateGroups();
      data = result('New');
      await action.updateGroups();
      await action.proxyDelayTest(proxy, _testUrl);
      action.setDelay(stale);
      old.complete(stale);
      await probe;
      expect(container.read(delayDataSourceProvider)[_testUrl], {'HK-01': 16});
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test(
      'a late probe cannot overwrite a same-name protocol replacement',
      () async {
        final started = Completer<void>();
        final old = Completer<Delay>();
        const proxy = Proxy(name: 'HK-01', type: 'ss');
        const newer = Proxy(name: 'HK-01', type: 'Vless');
        const fresh = Delay(name: 'HK-01', url: _testUrl, value: 16);
        const stale = Delay(name: 'HK-01', url: _testUrl, value: -1);
        when(() => core.testDelay(any())).thenAnswer((_) {
          if (started.isCompleted) return Future.value(fresh);
          started.complete();
          return old.future;
        });
        var data = result('New');
        when(core.getProxies).thenAnswer((_) async => data);
        final container = _delayContainer(buildContainer);
        final action = actionOf(container);
        await action.updateGroups();
        final probe = action.proxyDelayTest(proxy, _testUrl);
        await started.future;
        container.read(delayDataSourceProvider.notifier).setDelays(const [
          Delay(name: 'HK-01', url: 'https://other.test', value: 45),
          Delay(name: 'New', url: _testUrl, value: 19),
        ]);
        action.setDelay(stale);
        data = result('New').copyWith(
          proxies: {
            ...result('New').proxies,
            'HK-01': <String, dynamic>{'name': 'HK-01', 'type': 'Vless'},
          },
        );
        await action.updateGroups();
        expect(container.read(groupsProvider).single.all.single.type, 'Vless');
        expect(container.read(delayDataSourceProvider), {
          _testUrl: {'New': 19},
        });
        await action.proxyDelayTest(newer, _testUrl);
        action.setDelay(stale);
        expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], 16);
        old.complete(stale);
        await probe;
        expect(container.read(delayDataSourceProvider)[_testUrl], {
          'HK-01': 16,
          'New': 19,
        });
        expect(container.read(pendingDelayTestsProvider), isEmpty);
      },
    );

    test(
      'a provider can replace only the endpoint of a running probe',
      () async {
        final old = Completer<Delay>();
        const stale = Delay(name: 'HK-01', url: _testUrl, value: -1);
        const fresh = Delay(name: 'HK-01', url: _testUrl, value: 16);
        when(() => core.testDelay(any())).thenAnswer((_) => old.future);
        var tag = 'first';
        when(core.getProxies).thenAnswer((_) async {
          final data = result('Group');
          data.proxies['HK-01']['provider-name'] = 'subscription';
          data.proxies['HK-01']['endpoint-tag'] = tag;
          return data;
        });
        final container = _delayContainer(buildContainer);
        final action = actionOf(container);
        await action.updateGroups();
        final cache = container.read(delayDataSourceProvider.notifier);
        cache.setDelay(stale);
        await action.updateGroups();
        expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], -1);
        final probe = action.proxyDelayTest(_proxy, _testUrl);
        tag = 'second';
        await action.updateGroups();
        expect(container.read(delayDataSourceProvider), isEmpty);
        cache.setDelay(fresh);
        old.complete(stale);
        await probe;
        expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], 16);
        expect(container.read(pendingDelayTestsProvider), isEmpty);
      },
    );

    test('a queued automatic check belongs to its original endpoint', () async {
      when(core.getProxies).thenAnswer((_) async {
        final data = result('Group');
        data.proxies['HK-01']['endpoint-tag'] = 'current';
        return data;
      });
      final container = _delayContainer(buildContainer);
      final action = actionOf(container);
      await action.updateGroups();
      Delay event(String tag, int value) => Delay.fromJson({
        'name': 'HK-01',
        'url': _testUrl,
        'value': value,
        'endpoint-tag': tag,
      });
      action.setDelay(event('current', 17));
      action.setDelay(event('previous', -1));
      await Future<void>.delayed(renderThrottleDuration * 2);
      expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], 17);
    });

    test('a slower refresh cannot replace newer groups', () async {
      final old = Completer<ProxiesData>();
      var calls = 0;
      when(core.getProxies).thenAnswer((_) async {
        return calls++ == 0 ? old.future : result('New');
      });
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      final action = actionOf(container);
      final first = action.updateGroups();
      await action.updateGroups();
      expect(container.read(groupsProvider).single.name, 'New');
      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(const Delay(name: 'New', url: _testUrl, value: 42));
      old.complete(result('Old'));
      await first;
      expect(container.read(groupsProvider).single.name, 'New');
      expect(container.read(delayDataSourceProvider)[_testUrl]?['New'], 42);
    });

    test(
      'returning to a profile does not revive an old group refresh',
      () async {
        final old = Completer<ProxiesData>();
        when(core.getProxies).thenAnswer((_) => old.future);
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        final first = actionOf(container).updateGroups();
        container.read(currentProfileIdProvider.notifier).value = 2;
        container.read(currentProfileIdProvider.notifier).value = 1;
        old.complete(result('Old'));
        await first;
        expect(container.read(groupsProvider), isEmpty);
      },
    );

    test('a stale failure neither retries nor clears a newer list', () async {
      final old = Completer<ProxiesData>();
      var calls = 0;
      when(core.getProxies).thenAnswer((_) async {
        if (calls++ == 0) return old.future;
        if (calls == 2) return result('New');
        throw StateError('stale retry');
      });
      final container = buildContainer();
      final action = actionOf(container);
      final first = action.updateGroups();
      await action.updateGroups();
      old.completeError(StateError('stale failure'));
      await first;
      expect(calls, 2);
      expect(container.read(groupsProvider).single.name, 'New');
    });

    test('a queued refresh cannot run after a profile switch', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      when(core.getProxies).thenAnswer((_) async => result('Old'));
      actionOf(container).updateGroupsDebounce();
      container.read(currentProfileIdProvider.notifier).value = 2;
      debouncer.flush(FunctionTag.updateGroups);
      await Future<void>.delayed(Duration.zero);
      verifyNever(core.getProxies);
    });

    test('losing the core preserves the last completed list', () async {
      final old = Completer<ProxiesData>();
      when(core.getProxies).thenAnswer((_) => old.future);
      final container = buildContainer();
      container.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      container.read(groupsProvider.notifier).value = [
        _group('Visible', const []),
      ];
      final first = actionOf(container).updateGroups();
      container.read(coreStatusProvider.notifier).value =
          CoreStatus.disconnected;
      old.complete(result('Old'));
      await first;
      expect(container.read(groupsProvider).single.name, 'Visible');
    });

    test('publishes the groups derived from core proxy data', () async {
      when(core.getProxies).thenAnswer(
        (_) async => ProxiesData(
          all: const ['Proxy', 'Direct'],
          proxies: Map<String, dynamic>.from({
            'Proxy': Map<String, dynamic>.from({
              'name': 'Proxy',
              'type': 'Selector',
              'now': 'HK-01',
              'all': ['HK-01'],
            }),
            'Direct': Map<String, dynamic>.from({
              'name': 'Direct',
              'type': 'Direct',
            }),
            'HK-01': Map<String, dynamic>.from({'name': 'HK-01', 'type': 'ss'}),
          }),
        ),
      );
      final container = buildContainer();

      await actionOf(container).updateGroups();

      final groups = container.read(groupsProvider);
      expect(groups, isA<ProfileGroups>());
      expect(groups.map((group) => group.name), ['Proxy']);
      expect(groups.single.all.map((proxy) => proxy.name), ['HK-01']);
    });

    test(
      'publishes the groups once a retry succeeds after core throws',
      () async {
        var attempt = 0;
        when(core.getProxies).thenAnswer((_) async {
          attempt++;
          if (attempt == 1) {
            throw StateError('core down');
          }
          return ProxiesData(
            all: const ['Proxy', 'Direct'],
            proxies: Map<String, dynamic>.from({
              'Proxy': Map<String, dynamic>.from({
                'name': 'Proxy',
                'type': 'Selector',
                'now': 'HK-01',
                'all': ['HK-01'],
              }),
              'Direct': Map<String, dynamic>.from({
                'name': 'Direct',
                'type': 'Direct',
              }),
              'HK-01': Map<String, dynamic>.from({
                'name': 'HK-01',
                'type': 'ss',
              }),
            }),
          );
        });
        final container = buildContainer();

        await actionOf(container).updateGroups();

        final groups = container.read(groupsProvider);
        expect(groups.map((group) => group.name), ['Proxy']);
        verify(core.getProxies).called(2);
      },
    );

    test(
      'clears the groups once retry is exhausted after core throws',
      () async {
        when(core.getProxies).thenThrow(StateError('core down'));
        final container = buildContainer();
        container.read(groupsProvider.notifier).value = [
          _group('Stale', const []),
        ];

        container
            .read(delayDataSourceProvider.notifier)
            .setDelay(const Delay(name: 'Stale', url: _testUrl, value: 42));
        await actionOf(container).updateGroups();

        expect(container.read(groupsProvider), isEmpty);
        expect(container.read(delayDataSourceProvider)[_testUrl]?['Stale'], 42);
        verify(core.getProxies).called(3);
      },
    );

    test('empty snapshots do not retire working measurements', () async {
      when(core.getProxies).thenAnswer(
        (_) async => const ProxiesData(all: [], proxies: {}),
      );
      final container = buildContainer();
      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(const Delay(name: 'HK-01', url: _testUrl, value: 42));

      await actionOf(container).updateGroups();

      expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], 42);
      verify(core.getProxies).called(3);
    });

    test('a core status change alone does not clear the groups', () {
      final container = buildContainer();
      actionOf(container);
      container.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      container.read(groupsProvider.notifier).value = [
        _group('Stale', const []),
      ];

      container.read(coreStatusProvider.notifier).value =
          CoreStatus.disconnected;

      expect(container.read(groupsProvider).map((group) => group.name), [
        'Stale',
      ]);
    });
  });

  group('changeProxy', () {
    setUp(() {
      when(
        () => core.changeProxy(any()),
      ).thenAnswer((_) async => const ChangeProxyResult(changed: true));
      when(core.closeConnections).thenAnswer((_) async => true);
      when(core.resetConnections).thenAnswer((_) async => true);
    });

    test('closes connections when enabled', () async {
      final container = runningContainer();
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        closeConnections: true,
      );

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      verify(
        () => core.changeProxy(
          const ChangeProxyParams(groupName: 'Proxy', proxyName: 'HK-01'),
        ),
      ).called(1);
      verify(core.closeConnections).called(1);
      verifyNever(core.resetConnections);
    });

    test('resets connections instead when the setting is off', () async {
      final container = buildContainer();
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        closeConnections: false,
      );

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      verify(core.resetConnections).called(1);
      verifyNever(core.closeConnections);
    });

    test('a failing connection reset does not fail the switch', () async {
      when(core.closeConnections).thenThrow(
        const CoreMethodException(
          code: 'transport_disconnected',
          message: 'Core RPC client is closed',
        ),
      );
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      container.read(appSettingProvider.notifier).value = const AppSettingProps(
        closeConnections: true,
      );

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      verify(core.closeConnections).called(1);
      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-01',
      });
      expect(container.read(routeTrackerProvider).picks, 1);
    });

    test('skips the connection reset when the switch itself fails', () async {
      when(() => core.changeProxy(any())).thenThrow(StateError('core down'));
      final container = runningContainer();

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      verifyNever(core.closeConnections);
      verifyNever(core.resetConnections);
    });

    test(
      'skips the connection reset when the Core reports no change',
      () async {
        when(
          () => core.changeProxy(any()),
        ).thenAnswer((_) async => const ChangeProxyResult(changed: false));
        final container = runningContainer();

        await actionOf(
          container,
        ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

        verifyNever(core.closeConnections);
        verifyNever(core.resetConnections);
        expect(container.read(routeTrackerProvider).picks, 0);
      },
    );

    test('rolls the selection back when the Core answers a message', () async {
      when(() => core.changeProxy(any())).thenAnswer(
        (_) async => const ChangeProxyResult(message: 'proxy not exist'),
      );
      final container = buildContainer(profile: _selectedProfile('HK-00'));

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      verifyNever(core.closeConnections);
      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-00',
      });
    });

    test('commits the selection the Core accepted', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-01',
      });
    });

    test('rolls the selection back when the switch fails', () async {
      when(() => core.changeProxy(any())).thenThrow(StateError('core down'));
      final container = buildContainer(profile: _selectedProfile('HK-00'));

      await actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');

      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-00',
      });
    });

    test(
      'rolls back to the last selection the Core applied, not the last tap',
      () async {
        when(() => core.changeProxy(any())).thenThrow(StateError('core down'));
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        final action = actionOf(container);

        action.changeProxyDebounce('Proxy', 'HK-01');
        action.changeProxyDebounce('Proxy', 'HK-02');
        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'HK-02',
        });

        await action.changeProxy(groupName: 'Proxy', proxyName: 'HK-02');

        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'HK-00',
        });
        debouncer.cancel((FunctionTag.changeProxy, 'Proxy'));
      },
    );
  });

  group('changeProxy request ownership', () {
    late Map<String, Completer<ChangeProxyResult>> switches;

    setUp(() {
      switches = {};
      when(() => core.changeProxy(any())).thenAnswer((invocation) {
        final params =
            invocation.positionalArguments.single as ChangeProxyParams;
        return switches.putIfAbsent(params.proxyName, Completer.new).future;
      });
      when(core.closeConnections).thenAnswer((_) async => true);
      when(core.resetConnections).thenAnswer((_) async => true);
      addTearDown(() {
        debouncer.cancel((FunctionTag.changeProxy, 'Proxy'));
        debouncer.cancel((FunctionTag.changeProxy, 'Media'));
        debouncer.cancel(FunctionTag.updateGroups);
      });
    });

    void selectOtherProfile(ProviderContainer container) {
      container
          .read(profilesProvider.notifier)
          .put(_selectedProfile('JP-00').copyWith(id: 2));
      container.read(currentProfileIdProvider.notifier).value = 2;
    }

    test(
      'a previous profile failure cannot roll back the current profile',
      () async {
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        final switching = actionOf(
          container,
        ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
        selectOtherProfile(container);

        switches['HK-01']!.completeError(StateError('old profile failed'));
        await switching;

        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'JP-00',
        });
        verifyNever(core.closeConnections);
        verifyNever(core.resetConnections);
      },
    );

    test(
      'a previous profile success cannot reset current connections',
      () async {
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        final switching = actionOf(
          container,
        ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
        selectOtherProfile(container);

        switches['HK-01']!.complete(const ChangeProxyResult(changed: true));
        await switching;

        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'JP-00',
        });
        verifyNever(core.closeConnections);
        verifyNever(core.resetConnections);
        expect(container.read(routeTrackerProvider).picks, 0);
      },
    );

    test('returning to a profile does not revive its old request', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      final switching = actionOf(
        container,
      ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
      selectOtherProfile(container);
      container.read(currentProfileIdProvider.notifier).value = 1;

      switches['HK-01']!.completeError(StateError('old session failed'));
      await switching;

      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-01',
      });
    });

    test(
      'an older failure cannot replace a newer accepted selection',
      () async {
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        final action = actionOf(container);
        final first = action.changeProxy(
          groupName: 'Proxy',
          proxyName: 'HK-01',
        );
        final second = action.changeProxy(
          groupName: 'Proxy',
          proxyName: 'HK-02',
        );
        switches['HK-02']!.complete(const ChangeProxyResult(changed: true));
        await second;

        switches['HK-01']!.completeError(StateError('old selection failed'));
        await first;

        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'HK-02',
        });
        expect(container.read(routeTrackerProvider).picks, 1);
      },
    );

    test('an older success does not reset a newer pending selection', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      final action = actionOf(container);
      final first = action.changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
      final second = action.changeProxy(groupName: 'Proxy', proxyName: 'HK-02');
      switches['HK-01']!.complete(const ChangeProxyResult(changed: true));
      await first;

      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-02',
      });
      verifyNever(core.closeConnections);
      verifyNever(core.resetConnections);
      expect(container.read(routeTrackerProvider).picks, 0);

      switches['HK-02']!.complete(const ChangeProxyResult(changed: true));
      await second;
      expect(container.read(routeTrackerProvider).picks, 1);
    });

    test(
      'a newer pending tap owns rollback while the first request fails',
      () async {
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        final action = actionOf(container);
        final first = action.changeProxy(
          groupName: 'Proxy',
          proxyName: 'HK-01',
        );
        action.changeProxyDebounce('Proxy', 'HK-02');
        switches['HK-01']!.completeError(StateError('old selection failed'));
        await first;

        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'HK-02',
        });
        final second = action.changeProxy(
          groupName: 'Proxy',
          proxyName: 'HK-02',
        );
        switches['HK-02']!.completeError(StateError('latest selection failed'));
        await second;
        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'HK-00',
        });
      },
    );

    test('a direct selection cancels the older pending tap', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      final action = actionOf(container);
      action.changeProxyDebounce('Proxy', 'HK-01');
      final switching = action.changeProxy(
        groupName: 'Proxy',
        proxyName: 'HK-02',
      );
      switches['HK-02']!.complete(const ChangeProxyResult(changed: true));
      await switching;

      debouncer.flush((FunctionTag.changeProxy, 'Proxy'));
      await Future<void>.delayed(Duration.zero);

      expect(switches.keys, ['HK-02']);
      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'HK-02',
      });
    });

    test('a pending tap cannot select a node in another profile', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      final action = actionOf(container);
      action.changeProxyDebounce('Proxy', 'HK-01');
      selectOtherProfile(container);

      debouncer.flush((FunctionTag.changeProxy, 'Proxy'));
      await Future<void>.delayed(Duration.zero);

      expect(container.read(currentProfileProvider)?.selectedMap, {
        'Proxy': 'JP-00',
      });
      verifyNever(() => core.changeProxy(any()));
    });

    test(
      'each group keeps independent request ownership and rollback',
      () async {
        final container = buildContainer(
          profile: _selectedProfile(
            'HK-00',
          ).copyWith(selectedMap: {'Proxy': 'HK-00', 'Media': 'US-00'}),
        );
        final action = actionOf(container);
        final first = action.changeProxy(
          groupName: 'Proxy',
          proxyName: 'HK-01',
        );
        final second = action.changeProxy(
          groupName: 'Media',
          proxyName: 'US-01',
        );
        switches['US-01']!.complete(const ChangeProxyResult(changed: true));
        await second;
        switches['HK-01']!.completeError(StateError('one group failed'));
        await first;

        expect(container.read(currentProfileProvider)?.selectedMap, {
          'Proxy': 'HK-00',
          'Media': 'US-01',
        });
        expect(container.read(routeTrackerProvider).picks, 1);
      },
    );

    for (final fails in [false, true]) {
      test(
        'a ${fails ? 'failed' : 'successful'} response is harmless after disposal',
        () async {
          final container = buildContainer(profile: _selectedProfile('HK-00'));
          final switching = actionOf(
            container,
          ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
          container.dispose();

          if (fails) {
            switches['HK-01']!.completeError(StateError('disposed request'));
          } else {
            switches['HK-01']!.complete(const ChangeProxyResult(changed: true));
          }
          await expectLater(switching, completes);
          verifyNever(core.closeConnections);
          verifyNever(core.resetConnections);
        },
      );
    }

    test('disposal cancels a pending debounced selection', () async {
      final container = buildContainer(profile: _selectedProfile('HK-00'));
      actionOf(container).changeProxyDebounce('Proxy', 'HK-01');
      container.dispose();

      debouncer.flush((FunctionTag.changeProxy, 'Proxy'));
      await Future<void>.delayed(Duration.zero);

      verifyNever(() => core.changeProxy(any()));
    });

    test(
      'a reset finishing after profile change does not announce a pick',
      () async {
        final reset = Completer<bool>();
        final started = Completer<void>();
        when(core.closeConnections).thenAnswer((_) {
          started.complete();
          return reset.future;
        });
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        container.read(appSettingProvider.notifier).value =
            const AppSettingProps(closeConnections: true);
        final switching = actionOf(
          container,
        ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
        switches['HK-01']!.complete(const ChangeProxyResult(changed: true));
        await started.future;
        selectOtherProfile(container);
        reset.complete(true);
        await switching;

        expect(container.read(routeTrackerProvider).picks, 0);
      },
    );

    test(
      'a reset finishing after disposal does not access providers',
      () async {
        final reset = Completer<bool>();
        final started = Completer<void>();
        when(core.closeConnections).thenAnswer((_) {
          started.complete();
          return reset.future;
        });
        final container = buildContainer(profile: _selectedProfile('HK-00'));
        container.read(appSettingProvider.notifier).value =
            const AppSettingProps(closeConnections: true);
        final switching = actionOf(
          container,
        ).changeProxy(groupName: 'Proxy', proxyName: 'HK-01');
        switches['HK-01']!.complete(const ChangeProxyResult(changed: true));
        await started.future;
        container.dispose();
        reset.complete(true);
        await expectLater(switching, completes);
      },
    );
  });

  group('proxyDelayTest', () {
    test('marks the node pending while it runs, then records it', () async {
      late ProviderContainer container;
      final observed = <bool>[];
      when(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).thenAnswer((
        _,
      ) async {
        observed.add(
          container.read(pendingDelayTestsProvider).containsKey(_delayKey),
        );
        return const Delay(name: 'HK-01', url: _testUrl, value: 128);
      });
      container = _delayContainer(buildContainer);

      await actionOf(container).proxyDelayTest(_proxy);

      expect(observed, [true]);
      expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], 128);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('keeps the last measurement when the Core does not answer', () async {
      when(
        () => core.testDelay(_delayTest(_testUrl, 'HK-01')),
      ).thenThrow(TimeoutException('no answer'));
      final container = _delayContainer(buildContainer);
      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(const Delay(name: 'HK-01', url: _testUrl, value: 42));

      await actionOf(container).proxyDelayTest(_proxy);

      expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], 42);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('falls back to untested when a throwing call had no value', () async {
      when(
        () => core.testDelay(_delayTest(_testUrl, 'HK-01')),
      ).thenThrow(StateError('channel is gone'));
      final container = _delayContainer(buildContainer);

      await actionOf(container).proxyDelayTest(_proxy);

      expect(container.read(delayDataSourceProvider)[_testUrl]?['HK-01'], null);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('does nothing when the resolved proxy name is empty', () async {
      final container = buildContainer();

      await actionOf(container).proxyDelayTest(const Proxy(name: '', type: ''));

      expect(container.read(delayDataSourceProvider), isEmpty);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
      verifyNever(() => core.testDelay(any()));
    });
  });

  group('delayTest', () {
    test(
      'a newly visible group takes the first free slot without dropping other work',
      () async {
        final container = _delayContainer(buildContainer);
        final action = actionOf(container);
        final first = Completer<void>();
        final rest = Completer<void>();
        final started = <String>[];
        when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer((
          call,
        ) async {
          final name =
              (call.positionalArguments.single as TestDelayParams).proxyName;
          started.add(name);
          await (name == 'Old 0' ? first : rest).future;
          return Delay(name: name, url: _testUrl, value: 12);
        });
        final old = action.delayTestVisibleGroup(
          _group('Old', [
            for (var i = 0; i < maxConcurrentDelayTests * 3; i++)
              Proxy(name: 'Old $i', type: 'ss'),
          ]),
        );
        final independent = action.proxyDelayTest(_proxy);
        final next = action.delayTestVisibleGroup(
          _group('Next', const [Proxy(name: 'New', type: 'ss')]),
        );
        expect(started, hasLength(maxConcurrentDelayTests));
        first.complete();
        await Future<void>.delayed(Duration.zero);
        expect(started.last, 'New');
        expect(started, hasLength(maxConcurrentDelayTests + 1));
        rest.complete();
        await Future.wait([old, independent, next]);
        expect(started.toSet(), hasLength(maxConcurrentDelayTests * 3 + 2));
        expect(container.read(pendingDelayTestsProvider), isEmpty);
      },
    );

    test('measures every proxy and bumps the sort counter', () async {
      when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer(
        (invocation) async => Delay(
          name:
              (invocation.positionalArguments[0] as TestDelayParams).proxyName,
          url: _testUrl,
          value: 10,
        ),
      );
      final container = _delayContainer(buildContainer);
      final before = container.read(sortNumProvider);

      await actionOf(
        container,
      ).delayTest(const [_proxy, Proxy(name: 'HK-02', type: 'ss')]);

      final delays = container.read(delayDataSourceProvider)[_testUrl];
      expect(delays?['HK-01'], 10);
      expect(delays?['HK-02'], 10);
      expect(container.read(sortNumProvider), before + 1);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('lands a run of quick results in batches, not one per node', () async {
      when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer(
        (invocation) async => Delay(
          name:
              (invocation.positionalArguments[0] as TestDelayParams).proxyName,
          url: _testUrl,
          value: 10,
        ),
      );
      final container = _delayContainer(buildContainer);
      var delayChanges = 0;
      var pendingChanges = 0;
      container.listen(delayDataSourceProvider, (_, _) => delayChanges++);
      container.listen(pendingDelayTestsProvider, (_, _) => pendingChanges++);
      final proxies = List.generate(
        1000,
        (index) => Proxy(name: 'HK-$index', type: 'ss'),
      );

      await actionOf(container).delayTest(proxies);

      expect(
        container.read(delayDataSourceProvider)[_testUrl],
        hasLength(1000),
      );
      expect(container.read(pendingDelayTestsProvider), isEmpty);
      expect(delayChanges, 1);
      expect(pendingChanges, lessThanOrEqualTo(2));
    });

    test(
      'marks only nodes the pool runs as running, the rest queued',
      () async {
        final answers = <String, Completer<Delay>>{};
        when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer(
          (invocation) => answers
              .putIfAbsent(
                (invocation.positionalArguments[0] as TestDelayParams)
                    .proxyName,
                Completer<Delay>.new,
              )
              .future,
        );
        final container = _delayContainer(buildContainer);
        final proxies = List.generate(
          maxConcurrentDelayTests + 1,
          (index) => Proxy(name: 'HK-$index', type: 'ss'),
        );
        DelayTestPhase? phaseOf(int index) => container.read(
          pendingDelayTestsProvider,
        )[delayTestKey(_testUrl, 'HK-$index')];

        final run = actionOf(container).delayTest(proxies);

        expect(phaseOf(0), DelayTestPhase.running);
        expect(phaseOf(maxConcurrentDelayTests - 1), DelayTestPhase.running);
        expect(phaseOf(maxConcurrentDelayTests), DelayTestPhase.queued);

        answers['HK-0']!.completeError(TimeoutException('no answer'));
        await Future<void>.delayed(renderThrottleDuration * 2);

        expect(phaseOf(0), isNull);
        expect(phaseOf(maxConcurrentDelayTests), DelayTestPhase.running);

        for (final answer in answers.values) {
          if (!answer.isCompleted) {
            answer.completeError(TimeoutException('no answer'));
          }
        }
        await run;

        expect(container.read(pendingDelayTestsProvider), isEmpty);
      },
    );

    test('probes a node that appears twice only once', () async {
      when(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).thenAnswer(
        (_) async => const Delay(name: 'HK-01', url: _testUrl, value: 10),
      );
      final container = _delayContainer(buildContainer);

      await actionOf(container).delayTest(const [_proxy, _proxy]);

      verify(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).called(1);
    });

    test('passes the delay test timeout setting to the core', () async {
      when(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).thenAnswer(
        (_) async => const Delay(name: 'HK-01', url: _testUrl, value: 10),
      );
      final container = _delayContainer(buildContainer);
      container
          .read(appSettingProvider.notifier)
          .update((state) => state.copyWith(delayTestTimeout: 2000));

      await actionOf(container).delayTest(const [_proxy]);

      verify(
        () => core.testDelay(
          const TestDelayParams(
            proxyName: 'HK-01',
            testUrl: _testUrl,
            timeout: 2000,
          ),
        ),
      ).called(1);
    });

    test('testing groups probes a shared node once per test URL', () async {
      const otherUrl = 'http://other.test';
      when(() => core.testDelay(any())).thenAnswer(
        (invocation) async => Delay(
          url: (invocation.positionalArguments[0] as TestDelayParams).testUrl,
          name:
              (invocation.positionalArguments[0] as TestDelayParams).proxyName,
          value: 10,
        ),
      );
      final container = _delayContainer(buildContainer);
      final before = container.read(sortNumProvider);

      await actionOf(container).delayTestGroups([
        _group('A', const [_proxy]),
        _group('B', const [_proxy, Proxy(name: 'HK-02', type: 'ss')]),
        const Group(
          type: GroupType.URLTest,
          name: 'C',
          testUrl: otherUrl,
          all: [_proxy],
        ),
      ]);

      verify(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).called(1);
      verify(() => core.testDelay(_delayTest(_testUrl, 'HK-02'))).called(1);
      verify(() => core.testDelay(_delayTest(otherUrl, 'HK-01'))).called(1);
      expect(container.read(sortNumProvider), before + 1);
    });

    test(
      'testing a page group probes the nodes the timeout filter hides',
      () async {
        when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer(
          (invocation) async => Delay(
            name: (invocation.positionalArguments[0] as TestDelayParams)
                .proxyName,
            url: _testUrl,
            value: 10,
          ),
        );
        final container = _delayContainer(buildContainer);
        container
            .read(groupsProvider.notifier)
            .update(
              (_) => [
                _group('Proxy', const [
                  _proxy,
                  Proxy(name: 'HK-02', type: 'ss'),
                  Proxy(name: 'JP-01', type: 'ss'),
                ]),
              ],
            );
        container
            .read(delayDataSourceProvider.notifier)
            .setDelay(const Delay(url: _testUrl, name: 'HK-02', value: -1));
        container
            .read(proxiesStyleSettingProvider.notifier)
            .update((state) => state.copyWith(hideTimeoutProxies: true));
        container.read(queryProvider(QueryTag.proxies).notifier).value = 'HK';

        await actionOf(container).delayTestPageGroup('Proxy');

        verify(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).called(1);
        verify(() => core.testDelay(_delayTest(_testUrl, 'HK-02'))).called(1);
        verifyNever(() => core.testDelay(_delayTest(_testUrl, 'JP-01')));
      },
    );

    test(
      'a group tested away from the proxies page ignores its search',
      () async {
        when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer(
          (invocation) async => Delay(
            name: (invocation.positionalArguments[0] as TestDelayParams)
                .proxyName,
            url: _testUrl,
            value: 10,
          ),
        );
        final container = _delayContainer(buildContainer);
        container
            .read(groupsProvider.notifier)
            .update(
              (_) => [
                _group('Proxy', const [
                  _proxy,
                  Proxy(name: 'JP-01', type: 'ss'),
                ]),
              ],
            );
        container.listen(queryProvider(QueryTag.proxies), (_, _) {});
        container.read(queryProvider(QueryTag.proxies).notifier).value = 'HK';

        await actionOf(
          container,
        ).delayTestPageGroup('Proxy', matchSearch: false);

        verify(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).called(1);
        verify(() => core.testDelay(_delayTest(_testUrl, 'JP-01'))).called(1);
      },
    );

    test('a page group holds its testing mark until the run settles', () async {
      final release = Completer<Delay>();
      when(
        () => core.testDelay(_delayTest(_testUrl, 'HK-01')),
      ).thenAnswer((_) => release.future);
      final container = _delayContainer(buildContainer);
      container
          .read(groupsProvider.notifier)
          .update(
            (_) => [
              _group('Proxy', const [_proxy]),
            ],
          );

      final run = actionOf(container).delayTestPageGroup('Proxy');
      await actionOf(container).delayTestPageGroup('Proxy');

      expect(container.read(delayTestingGroupsProvider), {'Proxy'});
      release.completeError(
        const CoreMethodException(code: 'internal_error', message: 'boom'),
      );
      await run;

      verify(() => core.testDelay(_delayTest(_testUrl, 'HK-01'))).called(1);
      expect(container.read(delayTestingGroupsProvider), isEmpty);
    });

    test('stops the run once the transport is gone', () async {
      var calls = 0;
      when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer((_) async {
        calls++;
        throw const CoreMethodException(
          code: 'transport_disconnected',
          message: 'the Core is gone',
        );
      });
      final container = _delayContainer(buildContainer);
      final proxies = List.generate(
        maxConcurrentDelayTests * 3,
        (index) => Proxy(name: 'HK-$index', type: 'ss'),
      );

      await actionOf(container).delayTest(proxies);

      expect(calls, lessThanOrEqualTo(maxConcurrentDelayTests));
      expect(calls, lessThan(proxies.length));
      expect(container.read(delayDataSourceProvider), isEmpty);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('a proxy that answers nothing leaves the rest of the run', () async {
      var calls = 0;
      when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer((
        invocation,
      ) async {
        calls++;
        final name =
            (invocation.positionalArguments[0] as TestDelayParams).proxyName;
        if (name == 'HK-1') {
          throw TimeoutException('no answer');
        }
        return Delay(name: name, url: _testUrl, value: 10);
      });
      final container = _delayContainer(buildContainer);
      final proxies = List.generate(
        8,
        (index) => Proxy(name: 'HK-$index', type: 'ss'),
      );

      await actionOf(container).delayTest(proxies);

      expect(calls, proxies.length);
      final delays = container.read(delayDataSourceProvider)[_testUrl];
      expect(delays?.length, proxies.length - 1);
      expect(delays?['HK-1'], isNull);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('a proxy that fails leaves the rest of the run', () async {
      var calls = 0;
      when(() => core.testDelay(_delayTest(_testUrl))).thenAnswer((
        invocation,
      ) async {
        calls++;
        final name =
            (invocation.positionalArguments[0] as TestDelayParams).proxyName;
        if (name == 'HK-1') {
          throw const CoreMethodException(
            code: 'internal_error',
            message: 'internal panic',
          );
        }
        return Delay(name: name, url: _testUrl, value: 10);
      });
      final container = _delayContainer(buildContainer);
      final proxies = List.generate(
        8,
        (index) => Proxy(name: 'HK-$index', type: 'ss'),
      );

      await actionOf(container).delayTest(proxies);

      expect(calls, proxies.length);
      final delays = container.read(delayDataSourceProvider)[_testUrl];
      expect(delays?.length, proxies.length - 1);
      expect(delays?['HK-1'], isNull);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });

    test('drops every spinner when the Core goes away mid-run', () async {
      final release = Completer<Delay>();
      when(
        () => core.testDelay(_delayTest(_testUrl)),
      ).thenAnswer((_) => release.future);
      final container = _delayContainer(buildContainer);
      container.read(coreStatusProvider.notifier).value = CoreStatus.connected;

      final run = actionOf(
        container,
      ).delayTest(const [_proxy, Proxy(name: 'HK-02', type: 'ss')]);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(pendingDelayTestsProvider), isNotEmpty);

      container.read(coreStatusProvider.notifier).value =
          CoreStatus.disconnected;
      expect(container.read(pendingDelayTestsProvider), isEmpty);

      release.complete(const Delay(name: 'HK-01', url: _testUrl, value: 10));
      await run;

      expect(container.read(delayDataSourceProvider), isEmpty);
      expect(container.read(pendingDelayTestsProvider), isEmpty);
    });
  });

  group('updateProvider', () {
    test(
      'stores the refreshed provider and clears the updating flag',
      () async {
        final refreshed = _provider('geo', count: 5);
        final release = Completer<void>();
        when(
          () => core.updateExternalProvider('geo', type: any(named: 'type')),
        ).thenAnswer((_) => release.future);
        when(
          () => core.getExternalProvider('geo', type: any(named: 'type')),
        ).thenAnswer((_) async => refreshed);
        final container = buildContainer();
        container.read(providersProvider.notifier).value = [_provider('geo')];

        final update = actionOf(
          container,
        ).updateProvider(_provider('geo'), showLoading: true);

        expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isTrue);

        release.complete();
        await update;

        expect(container.read(providersProvider), [refreshed]);
        expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isFalse);
      },
    );

    testWidgets('the stale sweep does not interrupt the provider update', (
      tester,
    ) async {
      final refreshed = _provider('geo', count: 8);
      final release = Completer<void>();
      when(
        () => core.updateExternalProvider('geo', type: any(named: 'type')),
      ).thenAnswer((_) => release.future);
      when(
        () => core.getExternalProvider('geo', type: any(named: 'type')),
      ).thenAnswer((_) async => refreshed);
      final container = buildContainer();
      container.read(updatingActionProvider.notifier);
      container.read(providersProvider.notifier).value = [_provider('geo')];

      final update = actionOf(
        container,
      ).updateProvider(_provider('geo'), showLoading: true);

      await tester.pump(updatingStaleTimeout + updatingSweepInterval);

      expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isFalse);

      release.complete();

      await update;
      expect(container.read(providersProvider), [refreshed]);

      await tester.pump(Duration.zero);
    });

    testWidgets('a core disconnect clears the provider updating state', (
      tester,
    ) async {
      final release = Completer<void>();
      when(
        () => core.updateExternalProvider('geo', type: any(named: 'type')),
      ).thenAnswer((_) => release.future);
      when(
        () => core.getExternalProvider('geo', type: any(named: 'type')),
      ).thenAnswer((_) async => _provider('geo'));
      final container = buildContainer();
      container.read(coreStatusProvider.notifier).value = CoreStatus.connected;

      final update = actionOf(
        container,
      ).updateProvider(_provider('geo'), showLoading: true);

      expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isTrue);

      container.read(coreStatusProvider.notifier).value =
          CoreStatus.disconnected;
      await tester.pump();

      expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isFalse);

      release.complete();
      await update;
      await tester.pump(Duration.zero);
    });

    test('surfaces the core error without storing a provider', () async {
      when(() => core.updateExternalProvider('geo', type: any(named: 'type'))).thenThrow(
        const CoreMethodException(code: 'core_error', message: 'update failed'),
      );
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [_provider('geo')];

      await expectLater(
        actionOf(container).updateProvider(_provider('geo'), showLoading: true),
        throwsA(isA<CoreMethodException>()),
      );

      expect(container.read(providersProvider), [_provider('geo')]);
      expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isFalse);
      verifyNever(() => core.getExternalProvider(any(), type: any(named: 'type')));
    });

    test('clears the updating flag when core throws', () async {
      when(
        () => core.updateExternalProvider('geo', type: any(named: 'type')),
      ).thenThrow(StateError('boom'));
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [_provider('geo')];

      await expectLater(
        actionOf(container).updateProvider(_provider('geo'), showLoading: true),
        throwsStateError,
      );

      expect(container.read(isUpdatingProvider('provider_Proxy_geo')), isFalse);
    });

    test('a rule provider sharing a proxy provider name stays apart (#314)', () async {
      final proxy = _provider('same');
      final rule = _provider('same').copyWith(type: 'Rule');
      final refreshed = rule.copyWith(count: 9);
      when(
        () => core.updateExternalProvider('same', type: 'Rule'),
      ).thenAnswer((_) async {});
      when(
        () => core.getExternalProvider('same', type: 'Rule'),
      ).thenAnswer((_) async => refreshed);
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [proxy, rule];

      expect(await actionOf(container).updateProvider(rule), isTrue);

      expect(container.read(providersProvider), [proxy, refreshed]);
      expect(proxy.updatingKey, isNot(rule.updatingKey));
      verifyNever(() => core.updateExternalProvider('same', type: 'Proxy'));
    });
  });

  group('sideLoadExternalProvider', () {
    test('stores the provider after a successful side load', () async {
      final refreshed = _provider('rules', count: 3);
      final release = Completer<void>();
      when(
        () => core.sideLoadExternalProvider(
          providerName: 'rules',
          data: 'payload',
          type: any(named: 'type'),
        ),
      ).thenAnswer((_) => release.future);
      when(
        () => core.getExternalProvider('rules', type: any(named: 'type')),
      ).thenAnswer((_) async => refreshed);
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [_provider('rules')];

      final sideLoad = actionOf(container).sideLoadExternalProvider(
        _provider('rules'),
        'payload',
        showLoading: true,
      );

      expect(container.read(isUpdatingProvider('provider_Proxy_rules')), isTrue);

      release.complete();
      await sideLoad;

      expect(container.read(providersProvider), [refreshed]);
      expect(container.read(isUpdatingProvider('provider_Proxy_rules')), isFalse);
    });

    test('surfaces the core error and skips the refresh', () async {
      when(
        () => core.sideLoadExternalProvider(providerName: 'rules', data: 'bad', type: any(named: 'type')),
      ).thenThrow(
        const CoreMethodException(
          code: 'core_error',
          message: 'invalid payload',
        ),
      );
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [_provider('rules')];

      await expectLater(
        actionOf(container).sideLoadExternalProvider(_provider('rules'), 'bad'),
        throwsA(isA<CoreMethodException>()),
      );
      verifyNever(() => core.getExternalProvider(any(), type: any(named: 'type')));
    });
  });

  group('provider scope (#149)', () {
    test('a refresh answered after a profile switch writes nothing', () async {
      final release = Completer<void>();
      when(
        () => core.updateExternalProvider('geo', type: any(named: 'type')),
      ).thenAnswer((_) => release.future);
      when(
        () => core.getExternalProvider('geo', type: any(named: 'type')),
      ).thenAnswer((_) async => _provider('geo', count: 9));
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [_provider('geo')];

      final update = actionOf(container).updateProvider(_provider('geo'));
      await Future<void>.delayed(Duration.zero);
      container.read(currentProfileIdProvider.notifier).value = 7;
      release.complete();

      expect(await update, isFalse);
      expect(container.read(providersProvider), [_provider('geo')]);
    });

    test('a side-load answered after the provider changed kind writes '
        'nothing', () async {
      final release = Completer<void>();
      when(
        () => core.sideLoadExternalProvider(
          providerName: 'rules',
          data: 'payload',
          type: any(named: 'type'),
        ),
      ).thenAnswer((_) => release.future);
      when(
        () => core.getExternalProvider('rules', type: any(named: 'type')),
      ).thenAnswer((_) async => _provider('rules', count: 4));
      final container = buildContainer();
      container.read(providersProvider.notifier).value = [_provider('rules')];

      final sideLoad = actionOf(
        container,
      ).sideLoadExternalProvider(_provider('rules'), 'payload');
      await Future<void>.delayed(Duration.zero);
      final other = _provider('rules').copyWith(type: 'Rule');
      container.read(providersProvider.notifier).value = [other];
      release.complete();

      expect(await sideLoad, isFalse);
      expect(container.read(providersProvider), [other]);
    });

    test('a provider that is no longer listed is not side-loaded', () async {
      final container = buildContainer();

      expect(
        await actionOf(
          container,
        ).sideLoadExternalProvider(_provider('rules'), 'payload'),
        isFalse,
      );
      verifyNever(
        () => core.sideLoadExternalProvider(
          providerName: any(named: 'providerName'),
          data: any(named: 'data'),
          type: any(named: 'type'),
        ),
      );
    });
  });

  group('addToLocalProxies', () {
    const hongKong = CustomProxy(
      id: 5,
      definition: {'name': 'HK', 'type': 'ss', 'server': 'hk.example.com'},
    );

    late db.Database testDatabase;

    setUp(() async {
      testDatabase = db.Database(NativeDatabase.memory());
      db.database = testDatabase;
      await testDatabase.customProxies.put(hongKong.toCompanion('a0'));
    });

    tearDown(() => testDatabase.close());

    test(
      'adds the running proxy after the app proxies, without its dialer',
      () async {
        when(() => core.getProxyDefinition('SG')).thenAnswer(
          (_) async => {
            'name': 'SG',
            'type': 'ss',
            'server': 'sg.example.com',
            'dialer-proxy': 'Relay',
          },
        );

        await actionOf(buildContainer()).addToLocalProxies('SG');

        final proxies = await testDatabase.customProxiesDao.query().get();
        expect([for (final proxy in proxies) proxy.name], ['HK', 'SG']);
        expect(proxies.last.definition, {
          'name': 'SG',
          'type': 'ss',
          'server': 'sg.example.com',
        });
      },
    );

    test('adds nothing for a proxy an app proxy already holds', () async {
      when(
        () => core.getProxyDefinition('Hong Kong'),
      ).thenAnswer((_) async => {...hongKong.definition, 'name': 'Hong Kong'});

      await actionOf(buildContainer()).addToLocalProxies('Hong Kong');

      expect(await testDatabase.customProxiesDao.query().get(), [
        hongKong.copyWith(order: 'a0'),
      ]);
    });

    test('names a proxy the running config does not define', () async {
      when(() => core.getProxyDefinition('Gone')).thenAnswer((_) async => null);

      await expectLater(
        actionOf(buildContainer()).addToLocalProxies('Gone'),
        throwsA(
          isA<MessageException>().having(
            (error) => error.message,
            'message',
            currentAppLocalizations.customIssueMissingProxies('Gone'),
          ),
        ),
      );
    });
  });

  group('current profile mutations', () {
    test('updateCurrentGroupName writes the new group onto the profile', () {
      final profile = Profile.normal(label: 'p');
      final container = buildContainer(profile: profile);

      actionOf(container).updateCurrentGroupName('Proxy');

      expect(container.read(profilesProvider).single.currentGroupName, 'Proxy');
    });

    test('updateCurrentGroupName is a no-op for the same group', () {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(currentGroupName: 'Proxy');
      final container = buildContainer(profile: profile);

      actionOf(container).updateCurrentGroupName('Proxy');

      expect(container.read(profilesProvider).single, same(profile));
    });

    test('updateCurrentUnfoldSet is a no-op without a current profile', () {
      final container = buildContainer();

      expect(
        () => actionOf(container).updateCurrentUnfoldSet({'Proxy'}),
        returnsNormally,
      );
      expect(container.read(profilesProvider), isEmpty);
    });

    test('updateCurrentUnfoldSet stores the set on the current profile', () {
      final profile = Profile.normal(label: 'p');
      final container = buildContainer(profile: profile);

      actionOf(container).updateCurrentUnfoldSet({'Proxy', 'Auto'});

      expect(container.read(profilesProvider).single.unfoldSet, {
        'Proxy',
        'Auto',
      });
    });
  });
}
