import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/selection_sheet.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/node_status.dart';
import 'package:fl_clash/vps2vpn/servers.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _Proxies extends ProxiesAction {
  @override
  Future<void> delayTestVisibleGroup(Group group) =>
      delayTest(group.all, group.testUrl);

  @override
  void build() {}

  @override
  Future<void> delayTest(
    List<Proxy> proxies, [
    String? testUrl,
    bool diagnostic = false,
  ]) async {}
}

/// A delay run that lasts until the test lets it end.
class _HeldProxies extends _Proxies {
  final runs = <Completer<void>>[];
  final batches = <List<String>>[];
  final picks = <String>[];

  @override
  Future<void> changeProxy({
    required String groupName,
    required String proxyName,
  }) async {
    picks.add(proxyName);
  }

  _HeldProxies() {
    addTearDown(() {
      for (final run in runs) {
        if (!run.isCompleted) run.complete();
      }
    });
  }

  @override
  Future<void> delayTest(
    List<Proxy> proxies, [
    String? testUrl,
    bool diagnostic = false,
  ]) {
    final run = Completer<void>();
    runs.add(run);
    batches.add([for (final proxy in proxies) proxy.name]);
    return run.future;
  }
}

Future<ProviderContainer> _pumpPage(
  WidgetTester tester, {
  required List<Group> groups,
  String? selected,
  String Function()? profileUrl,
  Locale locale = const Locale('en'),
  _Proxies Function() proxies = _Proxies.new,
  bool settle = true,
  bool published = false,
  bool startOnHome = false,
}) async {
  const profile = Profile(
    id: 1,
    label: 'Fixture',
    autoUpdateDuration: Duration(hours: 1),
  );
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles([profile])),
      currentProfileProvider.overrideWith(
        (_) => profile.copyWith(url: profileUrl?.call() ?? profile.url),
      ),
      currentProfileIdProvider.overrideWithBuild((_, _) => profile.id),
      if (!published)
        currentGroupsStateProvider.overrideWith(
          (_) => GroupsState(value: List.of(groups)),
        ),
      for (final group in groups)
        selectedProxyNameProvider(group.name).overrideWithValue(selected),
      isStartProvider.overrideWithValue(false),
      proxiesActionProvider.overrideWith(proxies),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  if (published) {
    container.read(groupsProvider.notifier).value = ProfileGroups(
      groupProfileKey(container.read(currentProfileProvider)),
      groups,
    );
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        includeNavigatorKey: false,
        locale: locale,
        child: startOnHome
            ? Consumer(
                builder: (context, ref, _) {
                  vpsAutoTestOnce(ref, groups.single);
                  return const SizedBox();
                },
              )
            : const VpsServersPage(),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump();
  }
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Exercise the same group and action widths as the shipped UI.
    final font = FontLoader('Inter');
    for (final weight in ['Regular', 'Medium', 'SemiBold']) {
      font.addFont(rootBundle.load('assets/fonts/Inter-$weight.ttf'));
    }
    await font.load();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.rebind();
  });

  for (final locale in ['en', 'zh']) {
    for (final selected in [vpsSmartGroupName, 'Fixture node']) {
      testWidgets(
        '$locale smart line identifies whether it is selected: $selected',
        (tester) async {
          tester.view.physicalSize = const Size(1100, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await _pumpPage(
            tester,
            locale: Locale(locale),
            selected: selected,
            groups: const [
              Group(
                name: 'Main',
                type: GroupType.Selector,
                all: [
                  Proxy(name: vpsSmartGroupName, type: 'URLTest'),
                  Proxy(name: 'Fixture node', type: 'Vless'),
                ],
              ),
            ],
          );
          final active = locale == 'en' ? 'In use · auto' : '使用中 · 自动选择';
          final idle = locale == 'en' ? 'Picks for you' : '推荐 · 自动选择';
          expect(
            find.text(
              selected == vpsSmartGroupName ? active : idle,
              findRichText: true,
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              selected == vpsSmartGroupName ? idle : active,
              findRichText: true,
            ),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'resizing reveals the selected group without undoing manual scroll',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = await _pumpPage(
        tester,
        groups: [
          for (var i = 10; i <= 21; i++)
            Group(name: 'Region $i', type: GroupType.Selector),
        ],
      );
      final horizontal = find.byWidgetPredicate(
        (widget) =>
            widget is SingleChildScrollView &&
            widget.scrollDirection == Axis.horizontal,
      );
      expect(horizontal, findsNothing);
      await tester.tap(find.text('Region 21'));
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(700, 800);
      await tester.pumpAndSettle();
      expect(horizontal, findsOneWidget);
      final viewport = tester.getRect(horizontal);
      final chosen = tester.getRect(find.text('Region 21'));
      expect(chosen.left, greaterThanOrEqualTo(viewport.left));
      expect(chosen.right, lessThanOrEqualTo(viewport.right));

      final scroll = tester
          .widget<SingleChildScrollView>(horizontal)
          .controller!;
      scroll.jumpTo(0);
      container.read(vpsNodeStatusProvider.notifier).set([
        const VpsNodeStatus(
          group: 'Main',
          names: ['Another node'],
          state: VpsNodeState.congested,
        ),
      ], owner: container.read(vpsNodeStatusOwnerProvider));
      await tester.pumpAndSettle();
      expect(scroll.offset, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [400.0, 700.0, 1100.0]) {
    testWidgets('2000 nodes at ${width.toInt()} px are built only as they '
        'scroll into view, and the last one is reachable', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final nodes = [
        for (var i = 0; i < 2000; i++) Proxy(name: 'Node $i', type: 'Vless'),
      ];
      await _pumpPage(
        tester,
        groups: [Group(name: 'Main', type: GroupType.Selector, all: nodes)],
      );
      final built = find.textContaining(RegExp(r'^Node \d+$'));
      expect(built, findsWidgets);
      expect(tester.widgetList(built).length, lessThan(200));
      expect(find.text('Node 0'), findsOneWidget);
      // Row heights are estimated until laid out, so the end moves while
      // jumping to it; a few jumps settle it.
      final position = tester
          .state<ScrollableState>(
            find
                .byWidgetPredicate(
                  (w) =>
                      w is Scrollable && w.axisDirection == AxisDirection.down,
                )
                .first,
          )
          .position;
      for (var i = 0; i < 10; i++) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pump();
      }
      expect(find.text('Node 1999'), findsOneWidget);
      expect(find.text('Node 0'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('opening nodes adopts the home test until its last result', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final held = _HeldProxies();
    final container = await _pumpPage(
      tester,
      proxies: () => held,
      startOnHome: true,
      settle: false,
      groups: [
        Group(
          name: 'Home batch',
          type: GroupType.Selector,
          all: [
            for (var i = 0; i < 300; i++)
              Proxy(name: 'Server $i', type: 'Vless'),
          ],
        ),
      ],
    );
    expect(held.runs, hasLength(1));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          includeNavigatorKey: false,
          locale: Locale('en'),
          child: VpsServersPage(),
        ),
      ),
    );
    await tester.pump();
    final url = container.read(realTestUrlProvider());
    final delays = container.read(delayDataSourceProvider.notifier);
    Future<void> publish(int index, int ms) async {
      delays.setDelay(Delay(name: 'Server $index', url: url, value: ms));
      await tester.pump();
    }

    await publish(0, 20);
    expect(find.text('Fastest'), findsOneWidget);
    var builds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is VpsServersPage) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (var i = 0; i < 20; i++) {
      await publish(299 - i, 80 + i);
    }
    expect(builds, 0);
    expect(find.text('Server 299'), findsNothing);
    expect(find.text('Testing…'), findsOneWidget);
    await tester.tap(find.text('Testing…'));
    await tester.pump();
    expect(held.runs, hasLength(1));
    await publish(299, 10);
    expect(find.text('Server 299'), findsNothing);
    held.runs.single.complete();
    await tester.pumpAndSettle();
    expect(find.text('Server 299'), findsOneWidget);
    expect(find.text('Test'), findsOneWidget);
  });

  testWidgets(
    'batch samples only rebuild the page when recommendations change',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final held = _HeldProxies();
      final container = await _pumpPage(
        tester,
        proxies: () => held,
        settle: false,
        groups: [
          Group(
            name: 'Batch results',
            type: GroupType.Selector,
            all: [
              for (var i = 0; i < 300; i++)
                Proxy(name: 'Server $i', type: 'Vless'),
            ],
          ),
        ],
      );
      final url = container.read(realTestUrlProvider());
      final delays = container.read(delayDataSourceProvider.notifier);
      Future<void> publish(int index, int ms) async {
        delays.setDelay(Delay(name: 'Server $index', url: url, value: ms));
        await tester.pump();
      }

      await publish(0, 20);
      expect(find.text('Fastest'), findsOneWidget);
      var builds = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is VpsServersPage) builds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      await publish(299, 80);
      await publish(1, 50);
      expect(find.text('50 ms'), findsOneWidget);
      expect(builds, 0);
      expect(container.exists(delayProvider(proxyName: 'Server 299')), isFalse);
      await publish(299, 10);
      expect(find.text('Fastest'), findsNothing);
      expect(find.text('Server 299'), findsNothing);
      debugOnRebuildDirtyWidget = null;
      held.runs.single.complete();
      await tester.pumpAndSettle();
      expect(find.text('Server 299'), findsOneWidget);
      expect(find.text('Fastest'), findsOneWidget);
      expect(find.text('10 ms'), findsOneWidget);
    },
  );

  testWidgets('direct remains available but never wins the fastest badge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const url = 'https://example.org/';
    const group = Group(
      name: 'Main',
      hidden: false,
      type: GroupType.Selector,
      testUrl: url,
      all: [
        Proxy(name: 'Only VPN', type: 'Vless'),
        Proxy(name: 'DIRECT', type: 'Direct'),
      ],
    );
    final container = await _pumpPage(
      tester,
      groups: const [group],
      published: true,
    );
    container.read(delayDataSourceProvider.notifier).setDelays(const [
      Delay(name: 'Only VPN', url: url, value: 85),
      Delay(name: 'DIRECT', url: url, value: 10),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('10 ms'), findsOneWidget);
    expect(find.text('85 ms'), findsOneWidget);
    expect(find.text('Fastest'), findsOneWidget);
    expect(find.byKey(const ValueKey('DIRECT')).hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('Only VPN')),
        matching: find.text('Fastest'),
      ),
      findsOneWidget,
    );
    container
        .read(delayDataSourceProvider.notifier)
        .setDelay(const Delay(name: 'Only VPN', url: url, value: -1));
    await tester.pumpAndSettle();
    expect(find.text('Fastest'), findsNothing);
    expect(find.text('10 ms'), findsOneWidget);
  });

  testWidgets('sorting follows the inner selection and its test URL', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const inner = 'https://inner.example.org/';
    const outer = 'https://outer.example.org/';
    const main = Group(
      name: 'Nested sorting',
      type: GroupType.Selector,
      testUrl: outer,
      all: [
        Proxy(name: 'Single', type: 'Vless'),
        Proxy(name: 'Region', type: 'Selector'),
      ],
    );
    const region = Group(
      name: 'Region',
      type: GroupType.Selector,
      testUrl: inner,
      now: 'Leaf',
      all: [
        Proxy(name: 'Leaf', type: 'Vless'),
        Proxy(name: 'Other', type: 'Vless'),
      ],
    );
    final container = await _pumpPage(tester, groups: const [main]);
    container.read(groupsProvider.notifier).value = const [main, region];
    container.read(delayDataSourceProvider.notifier).setDelays(const [
      Delay(name: 'Single', url: outer, value: 50),
      Delay(name: 'Leaf', url: outer, value: 100),
      Delay(name: 'Leaf', url: inner, value: 10),
      Delay(name: 'Other', url: inner, value: 80),
    ]);
    await tester.pumpAndSettle();
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('Region'), lessThan(top('Single')));
    expect(find.text('10 ms'), findsOneWidget);
    container.read(groupsProvider.notifier).value = [
      main,
      region.copyWith(now: 'Other'),
    ];
    await tester.pumpAndSettle();
    expect(top('Region'), greaterThan(top('Single')));
    expect(find.text('80 ms'), findsOneWidget);
  });

  testWidgets('a new group starts before the previous test finishes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final held = _HeldProxies();
    await _pumpPage(
      tester,
      proxies: () => held,
      settle: false,
      groups: const [
        Group(
          name: 'First run',
          type: GroupType.Selector,
          all: [Proxy(name: 'Alpha', type: 'Vless')],
        ),
        Group(
          name: 'Second run',
          type: GroupType.Selector,
          all: [Proxy(name: 'Bravo', type: 'Vless')],
        ),
      ],
    );
    expect(held.runs, hasLength(1));
    await tester.tap(find.text('Second run'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Bravo'), findsOneWidget);
    expect(held.runs, hasLength(2));
    held.runs.first.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Testing…'), findsOneWidget);
    held.runs.last.complete();
    await tester.pumpAndSettle();
    expect(find.text('Testing…'), findsNothing);
  });

  testWidgets('waits for the new profile to publish its own members', (
    tester,
  ) async {
    var url = 'https://one.example.org/';
    final held = _HeldProxies();
    const old = Group(
      name: 'Shared',
      type: GroupType.Selector,
      hidden: false,
      all: [Proxy(name: 'Old', type: 'Vless')],
    );
    final container = await _pumpPage(
      tester,
      profileUrl: () => url,
      groups: const [old],
      proxies: () => held,
      settle: false,
      published: true,
    );
    held.runs.single.complete();
    await tester.pumpAndSettle();
    url = 'https://two.example.org/';
    container.invalidate(currentProfileProvider);
    await tester.pump();
    await tester.pump();
    expect(held.runs, hasLength(1));
    void publish(String name) {
      container.read(groupsProvider.notifier).value = ProfileGroups(
        groupProfileKey(container.read(currentProfileProvider)),
        [
          old.copyWith(
            all: [Proxy(name: name, type: 'Vless')],
          ),
        ],
      );
    }

    publish('New');
    await tester.pump();
    await tester.pump();
    expect(find.text('New'), findsOneWidget);
    publish('Replacement');
    await tester.pump();
    await tester.pump();
    expect(held.batches, [
      ['Old'],
      ['New'],
      ['Replacement'],
    ]);
    held.runs[1].complete();
    held.runs[2].complete();
    await tester.pumpAndSettle();
  });

  testWidgets('returning to a profile ignores its earlier unfinished run', (
    tester,
  ) async {
    const first = 'https://one.example.org/profile';
    var url = first;
    final held = _HeldProxies();
    final container = await _pumpPage(
      tester,
      profileUrl: () => url,
      proxies: () => held,
      settle: false,
      groups: const [
        Group(
          name: 'Profile switch',
          type: GroupType.Selector,
          all: [Proxy(name: 'Alpha', type: 'Vless')],
        ),
      ],
    );
    for (final next in ['https://two.example.org/profile', first]) {
      url = next;
      container.invalidate(currentProfileProvider);
      await tester.pump();
      await tester.pump();
    }
    expect(held.runs, hasLength(3));
    held.runs[0].complete();
    held.runs[1].complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Testing…'), findsOneWidget);
    held.runs.last.complete();
    await tester.pumpAndSettle();
    expect(find.text('Testing…'), findsNothing);
  });

  testWidgets('changing the test URL drops the old order and tests again', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const first = 'https://one.example.org/';
    const next = 'https://two.example.org/';
    final groups = [
      const Group(
        name: 'New URL',
        type: GroupType.Selector,
        testUrl: first,
        all: [
          Proxy(name: 'Alpha', type: 'Vless'),
          Proxy(name: 'Bravo', type: 'Vless'),
        ],
      ),
    ];
    final held = _HeldProxies();
    final container = await _pumpPage(
      tester,
      groups: groups,
      proxies: () => held,
      settle: false,
    );
    container.read(delayDataSourceProvider.notifier).setDelays([
      const Delay(name: 'Bravo', url: first, value: 10),
      const Delay(name: 'Alpha', url: first, value: 20),
      const Delay(name: 'Bravo', url: next, value: 0),
      const Delay(name: 'Alpha', url: next, value: 0),
    ]);
    held.runs.single.complete();
    await tester.pumpAndSettle();
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('Bravo'), lessThan(top('Alpha')));
    groups[0] = groups.single.copyWith(testUrl: next);
    container.invalidate(currentGroupsStateProvider);
    await tester.pump();
    await tester.pump();
    expect(top('Alpha'), lessThan(top('Bravo')));
    expect(held.runs, hasLength(2));
    container.read(delayDataSourceProvider.notifier).setDelays([
      const Delay(name: 'Bravo', url: next, value: 30),
      const Delay(name: 'Alpha', url: next, value: 40),
    ]);
    held.runs.last.complete();
    await tester.pumpAndSettle();
    expect(top('Bravo'), lessThan(top('Alpha')));
  });

  testWidgets('cards hold their places while delays come in', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final held = _HeldProxies();
    final container = await _pumpPage(
      tester,
      proxies: () => held,
      settle: false,
      groups: const [
        Group(
          name: 'Held order',
          type: GroupType.Selector,
          all: [
            Proxy(name: 'Alpha', type: 'Vless'),
            Proxy(name: 'Bravo', type: 'Vless'),
            Proxy(name: 'Charlie', type: 'Vless'),
          ],
        ),
      ],
    );
    final url = container.read(realTestUrlProvider());
    Future<void> delays(Map<String, int> values) async {
      container.read(delayDataSourceProvider.notifier).setDelays([
        for (final MapEntry(:key, :value) in values.entries)
          Delay(name: key, url: url, value: value),
      ]);
      await tester.pump();
    }

    List<String> order() {
      final names = ['Alpha', 'Bravo', 'Charlie'];
      return names..sort(
        (a, b) => tester
            .getTopLeft(find.text(a))
            .dy
            .compareTo(tester.getTopLeft(find.text(b)).dy),
      );
    }

    expect(order(), ['Alpha', 'Bravo', 'Charlie']);
    // The automatic run on opening is still going: results do not move cards.
    await delays({'Charlie': 50, 'Bravo': 100, 'Alpha': 200});
    expect(order(), ['Alpha', 'Bravo', 'Charlie']);

    held.runs.single.complete();
    await tester.pump();
    await tester.pump();
    expect(order(), ['Charlie', 'Bravo', 'Alpha']);

    // Retesting the fastest keeps it on top until its new result is in.
    await delays({'Charlie': 0});
    expect(order(), ['Charlie', 'Bravo', 'Alpha']);
    await delays({'Charlie': 300});
    expect(order(), ['Bravo', 'Alpha', 'Charlie']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signal bars, hover and a busy retest never select a node', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final held = _HeldProxies();
    final container = await _pumpPage(
      tester,
      proxies: () => held,
      settle: false,
      selected: 'Bravo',
      groups: const [
        Group(
          name: 'Main',
          type: GroupType.Selector,
          all: [
            Proxy(name: 'Alpha', type: 'Vless'),
            Proxy(name: 'Bravo', type: 'Vless'),
          ],
        ),
      ],
    );
    final url = container.read(realTestUrlProvider());
    Future<void> showDelay(int value) async {
      container
          .read(delayDataSourceProvider.notifier)
          .setDelay(Delay(name: 'Alpha', url: url, value: value));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    held.runs.single.complete();
    await showDelay(52);
    final number = find.text('52 ms');
    final bars = tester.getCenter(number) - const Offset(0, 18);
    await tester.tapAt(bars);
    await tester.pump();
    expect(held.batches.last, ['Alpha']);
    expect(held.picks, isEmpty);
    final count = held.batches.length;
    await showDelay(0);
    await tester.tapAt(bars);
    await tester.pump();
    expect(held.batches, hasLength(count));
    expect(held.picks, isEmpty);
    held.runs.last.complete();
    await showDelay(52);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(bars);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('retest')), findsOneWidget);
    expect(number, findsOneWidget);
    await tester.tap(number);
    expect(held.batches, hasLength(count + 1));
    expect(held.picks, isEmpty);
    await tester.tap(find.text('Alpha'));
    expect(held.picks, ['Alpha']);
  });

  test('one to three cards per row, as before', () {
    expect(vpsNodeColumns(300), 1);
    expect(vpsNodeColumns(519), 1);
    expect(vpsNodeColumns(520), 2);
    expect(vpsNodeColumns(819), 2);
    expect(vpsNodeColumns(820), 3);
    expect(vpsNodeColumns(600, titleSize: 21), 1);
    expect(vpsNodeColumns(900, titleSize: 21), 2);
    expect(vpsNodeColumns(1100, titleSize: 21), 3);
  });

  group("a server's lines fold into its group", () {
    Proxy line(String name) => Proxy(name: name, type: 'Hysteria2');
    Group server(String name) => Group(
      name: name,
      type: GroupType.URLTest,
      all: [line('$name Hysteria2'), line('$name Reality')],
    );
    final sg = server('SG ×2');
    final la = server('LA');
    final main = Group(
      name: 'Proxy',
      type: GroupType.Selector,
      all: [
        const Proxy(name: vpsSmartGroupName, type: 'Fallback'),
        const Proxy(name: 'Auto', type: 'URLTest'),
        const Proxy(name: 'SG ×2', type: 'URLTest'),
        const Proxy(name: 'LA', type: 'URLTest'),
        ...sg.all,
        ...la.all,
      ],
    );
    final auto = Group(
      name: 'Auto',
      type: GroupType.URLTest,
      all: [...sg.all, ...la.all],
    );

    test('as our panel lists them', () {
      final fold = vpsFoldedLines([main, auto, sg, la], main);
      expect(fold.servers, {'SG ×2', 'LA'});
      expect(fold.folded, {
        ...sg.all.map((p) => p.name),
        ...la.all.map((p) => p.name),
      });
    });

    test('but the line in use stays', () {
      final fold = vpsFoldedLines(
        [main, auto, sg, la],
        main,
        selected: 'LA Reality',
      );
      expect(fold.folded, isNot(contains('LA Reality')));
      expect(fold.folded, contains('LA Hysteria2'));
    });

    test('not into one group over every line, nor one server alone', () {
      final one = Group(
        name: 'Proxy',
        type: GroupType.Selector,
        all: [
          const Proxy(name: 'Auto', type: 'URLTest'),
          ...auto.all,
        ],
      );
      expect(vpsFoldedLines([one, auto], one).folded, isEmpty);
      final single = Group(
        name: 'Proxy',
        type: GroupType.Selector,
        all: [
          const Proxy(name: 'SG ×2', type: 'URLTest'),
          ...sg.all,
        ],
      );
      expect(vpsFoldedLines([single, sg], single).folded, isEmpty);
    });

    test('cards are sorted by what choosing them means', () {
      final all = main.copyWith(
        all: [
          ...main.all,
          const Proxy(name: 'Site', type: 'Selector'),
          const Proxy(name: 'DIRECT', type: 'Direct'),
        ],
      );
      const site = Group(
        name: 'Site',
        type: GroupType.Selector,
        all: [Proxy(name: 'Proxy', type: 'Selector')],
      );
      final kinds = vpsNodeKinds([all, auto, sg, la, site], all);
      expect(kinds[vpsSmartGroupName], VpsNodeKind.auto);
      expect(kinds['Auto'], VpsNodeKind.auto);
      expect(kinds['SG ×2'], VpsNodeKind.node);
      expect(kinds['LA Reality'], VpsNodeKind.node);
      expect(kinds['Site'], VpsNodeKind.follow);
      expect(kinds['DIRECT'], VpsNodeKind.builtin);
    });

    test('one group over the listed lines is their auto', () {
      final one = Group(
        name: 'Proxy',
        type: GroupType.Selector,
        all: [
          const Proxy(name: 'Auto', type: 'URLTest'),
          ...auto.all,
        ],
      );
      expect(vpsNodeKinds([one, auto], one)['Auto'], VpsNodeKind.auto);
    });

    test('groups the main one never leads to route sites', () {
      const site = Group(
        name: 'Netflix',
        type: GroupType.Selector,
        all: [Proxy(name: 'Proxy', type: 'Selector')],
      );
      final roles = vpsGroupRoles([site, auto, main, sg, la], main);
      expect(roles.lines, ['Proxy', 'Auto', 'SG ×2', 'LA']);
      expect(roles.rules, ['Netflix']);
    });

    testWidgets(
      'groups that route sites get their own row and picker section',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        const site = Group(
          name: 'Netflix',
          type: GroupType.Selector,
          all: [
            Proxy(name: 'Proxy', type: 'Selector'),
            Proxy(name: 'DIRECT', type: 'Direct'),
          ],
        );
        await _pumpPage(tester, groups: [site, main, auto, sg, la]);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('Netflix')).dy,
          greaterThan(tester.getTopLeft(find.text('Lines')).dy),
        );
        expect(
          tester.getCenter(find.text('Netflix')).dy,
          closeTo(tester.getCenter(find.text('By site')).dy, 4),
        );
        expect(find.text('Automatic'), findsOneWidget);
        await tester.tap(find.text('Netflix'));
        await tester.pumpAndSettle();
        expect(find.text('Follow a group'), findsOneWidget);
        expect(find.text('Without a node'), findsOneWidget);
        expect(tester.takeException(), isNull);
        tester.view.physicalSize = const Size(280, 780);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Netflix'));
        await tester.pumpAndSettle();
        expect(find.text('Lines'), findsOneWidget);
        expect(find.text('By site'), findsOneWidget);
      },
    );

    testWidgets('the page shows servers, not every line', (tester) async {
      tester.view.physicalSize = const Size(1100, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpPage(tester, groups: [main, auto, sg, la]);
      expect(find.textContaining('Hysteria2'), findsNothing);
      expect(find.textContaining('Reality'), findsNothing);
      expect(find.textContaining('LA'), findsWidgets);
      expect(
        find.textContaining('Switches among 2 nodes', findRichText: true),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    });
  });

  for (final locale in ['en', 'zh']) {
    testWidgets('compact group picker keeps long names accessible ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(364, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const long = 'International roaming and streaming · Southeast Asia × 2';
      await _pumpPage(
        tester,
        locale: Locale(locale),
        groups: [
          for (final name in ['Main', long, 'Cloud', 'Media', 'Manual', 'Asia'])
            Group(name: name, type: GroupType.Selector),
        ],
      );
      expect(find.text('Cloud'), findsNothing);
      await tester.tap(find.text('Main'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectionSheet<String>), findsOneWidget);
      expect(tester.widget<Text>(find.text(long)).maxLines, isNull);
      await tester.tap(find.text(long));
      await tester.pumpAndSettle();
      expect(find.byType(SelectionSheet<String>), findsNothing);
      final sort = find.text(locale == 'zh' ? '延迟从低到高' : 'Fastest first');
      await tester.tap(sort);
      await tester.pumpAndSettle();
      final listed = find.text(locale == 'zh' ? '订阅原顺序' : 'As subscribed');
      await tester.tap(listed);
      await tester.pumpAndSettle();
      expect(listed, findsOneWidget);
      expect(sort, findsNothing);
      expect(find.text(long), findsOneWidget);
      // The sort choice is shared across page instances.
      await tester.tap(listed);
      await tester.pumpAndSettle();
      await tester.tap(sort);
      await tester.pumpAndSettle();
      expect(sort, findsOneWidget);
      for (final scale in [1.0, 1.5, 2.0]) {
        tester.view.physicalSize = Size(scale == 1.5 ? 320 : 364, 800);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpAndSettle();
        final selected = tester.getRect(find.text(long));
        expect(selected.width, greaterThan(90));
        expect(selected.overlaps(tester.getRect(sort)), isFalse);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text(long));
      await tester.pumpAndSettle();
      expect(find.byType(SelectionSheet<String>), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SelectionSheet<String>), findsNothing);
      expect(find.text(long), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
