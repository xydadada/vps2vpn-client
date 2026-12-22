import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/service_status.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/servers.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _profile = Profile(
  id: 1,
  autoUpdateDuration: Duration.zero,
  selectedMap: {'GLOBAL': 'ExampleProxy'},
);
const _global = Group(
  type: GroupType.Selector,
  name: 'GLOBAL',
  hidden: true,
  now: 'DIRECT',
  all: [
    Proxy(name: 'DIRECT', type: 'Direct'),
    Proxy(name: 'ExampleProxy', type: 'ss'),
  ],
);
const _other = Group(
  type: GroupType.Selector,
  name: 'ThirdParty',
  hidden: false,
  now: 'ExampleProxy',
  all: [Proxy(name: 'ExampleProxy', type: 'ss')],
);

class _Ips extends OutboundIpProbe {
  @override
  RoutedProbeState<String, IpInfo> build() => const RoutedProbeState();
  @override
  void watch(String target) {}
  @override
  void unwatch(String target) {}
}

class _Services extends ServiceStatus {
  @override
  RoutedProbeState<ServiceTarget, ServiceCheck> build() =>
      const RoutedProbeState();
  @override
  void watch(ServiceTarget target) {}
  @override
  void unwatch(ServiceTarget target) {}
}

class _Actions extends ProxiesAction {
  final changes = <(String, String)>[];
  @override
  void build() {}
  @override
  Future<void> delayTestVisibleGroup(Group group) async {}
  @override
  Future<void> delayTest(
    List<Proxy> proxies, [
    String? testUrl,
    bool diagnostic = false,
  ]) async {}
  @override
  Future<void> delayTestGroups(List<Group> groups) async {}
  @override
  Future<void> changeProxy({
    required String groupName,
    required String proxyName,
  }) async {
    changes.add((groupName, proxyName));
  }
}

void main() {
  test('global mode uses its own group including a hidden built-in', () {
    expect(mainGroup([_other, _global], mode: Mode.global), _global);
    expect(mainGroup([_other, _global], mode: Mode.rule), _other);
    expect(mainGroup([_other], mode: Mode.global), isNull);
    expect(mainGroup([_other, _global], mode: Mode.direct), isNull);
    final custom = _global.copyWith(hidden: false, now: 'ExampleProxy');
    expect(mainGroup([custom, _other], mode: Mode.global), custom);
  });

  test('the selector the Core gave the smart line is the main one', () {
    final main = _other.copyWith(
      name: 'Proxy',
      all: const [
        Proxy(name: vpsSmartGroupName, type: 'URLTest'),
        Proxy(name: 'ExampleProxy', type: 'ss'),
      ],
    );
    expect(mainGroup([_other, main]), main);
    expect(mainGroup([_other]), _other);
  });

  test('reported nested selections resolve without saved-pick assumptions', () {
    final global = _global.copyWith(now: 'ThirdParty');
    final direct = _other.copyWith(now: 'DIRECT');
    expect(vpsServerNow([global, direct], global), 'DIRECT');
    expect(vpsServerNow([global, _other], global), 'ExampleProxy');
    expect(
      vpsServerNow([_global.copyWith(now: '')], _global.copyWith(now: '')),
      isNull,
    );
    final cycle = _other.copyWith(now: 'GLOBAL');
    expect(vpsServerNow([global, cycle], global), isNull);
  });

  Future<(ProviderContainer, _Actions)> pump(
    WidgetTester tester,
    Widget child,
  ) async {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final actions = _Actions();
    final c = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([_profile])),
        currentProfileIdProvider.overrideWithBuild((_, _) => _profile.id),
        groupsProvider.overrideWithBuild((_, _) => [_other, _global]),
        proxiesActionProvider.overrideWith(() => actions),
        outboundIpProbeProvider.overrideWith(_Ips.new),
        serviceStatusProvider.overrideWith(_Services.new),
        vpsMemberProvider.overrideWith((ref) async => null),
        localIpProvider.overrideWithValue(null),
      ],
    );
    addTearDown(c.dispose);
    globalState.container = c;
    c.read(viewSizeProvider.notifier).update((_) => const Size(1280, 1400));
    c
        .read(patchClashConfigProvider.notifier)
        .update((s) => s.copyWith(mode: Mode.global));
    c.read(runTimeProvider.notifier).value = 1;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: TestApp(locale: const Locale('en'), child: child),
      ),
    );
    await tester.pump();
    return (c, actions);
  }

  testWidgets(
    'Home and sidebar report Core DIRECT despite a saved remote pick',
    (tester) async {
      vpsTab.value = vpsTabHome;
      addTearDown(() => vpsTab.value = vpsTabHome);
      final (c, _) = await pump(tester, const VpsShell());
      expect(
        find.textContaining('Global mode is using a direct connection'),
        findsOneWidget,
      );
      expect(find.textContaining('All traffic is encrypted'), findsNothing);
      expect(find.text('DIRECT'), findsWidgets);
      c.read(groupsProvider.notifier).value = [
        _other,
        _global.copyWith(now: 'REJECT'),
      ];
      await tester.pump();
      expect(
        find.textContaining('Global mode is blocking traffic'),
        findsOneWidget,
      );
      c.read(groupsProvider.notifier).value = [
        _other,
        _global.copyWith(now: ''),
      ];
      await tester.pump();
      expect(
        find.textContaining('global outbound is not confirmed'),
        findsOneWidget,
      );
      expect(find.textContaining('All traffic is encrypted'), findsNothing);
      c.read(groupsProvider.notifier).value = [
        _other,
        _global.copyWith(now: 'ThirdParty'),
      ];
      await tester.pump();
      expect(
        find.textContaining('Global mode; current outbound: ExampleProxy'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets('third-party rules make no geographic routing promises', (
    tester,
  ) async {
    final (c, _) = await pump(tester, const VpsHomePage());
    c
        .read(patchClashConfigProvider.notifier)
        .update((s) => s.copyWith(mode: Mode.rule));
    await tester.pump();
    expect(find.text('Traffic follows your routing rules.'), findsOneWidget);
    expect(find.textContaining('Traffic abroad'), findsNothing);
    expect(find.textContaining('Global mode is using'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Nodes exposes built-in GLOBAL and dispatches to that selector', (
    tester,
  ) async {
    final (c, actions) = await pump(tester, const VpsServersPage());
    expect(find.text('GLOBAL'), findsOneWidget);
    await tester.tap(find.text('ExampleProxy'));
    await tester.pump();
    expect(actions.changes, [('GLOBAL', 'ExampleProxy')]);
    await tester.tap(find.text('ThirdParty'));
    await tester.pump();
    await tester.tap(find.text('ExampleProxy'));
    expect(actions.changes.last, ('ThirdParty', 'ExampleProxy'));
    c
        .read(patchClashConfigProvider.notifier)
        .update((s) => s.copyWith(mode: Mode.rule));
    await tester.pump();
    expect(find.text('GLOBAL'), findsNothing);
    c
        .read(patchClashConfigProvider.notifier)
        .update((s) => s.copyWith(mode: Mode.global));
    await tester.pump();
    await tester.tap(find.text('ExampleProxy'));
    expect(actions.changes.last, ('GLOBAL', 'ExampleProxy'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
