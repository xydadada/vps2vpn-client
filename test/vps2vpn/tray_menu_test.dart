import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/tray_menu.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:rust_api/tray.dart';

import '../helpers/test_profiles.dart';

const _proxy = Group(
  type: GroupType.Selector,
  name: 'Proxy',
  hidden: false,
  now: 'Tokyo',
  all: [
    Proxy(name: 'Tokyo', type: 'Hysteria2'),
    Proxy(name: 'Osaka', type: 'Hysteria2'),
  ],
);

List<String> _labels(List<TrayMenuItem> items) => [
  for (final item in items)
    switch (item) {
      TrayMenuAction(:final label) => label,
      TrayMenuCheckbox(:final label) => label,
      _ => '-',
    },
];

void main() {
  late ProviderContainer c;

  setUp(() {
    final upstream = vps2vpnUpstreamUi;
    final advanced = vps2vpnAdvancedMode;
    final locale = getLocaleForString(currentAppLocalizations.localeName)!;
    final intl = Intl.defaultLocale;
    addTearDown(() {
      vps2vpnUpstreamUi = upstream;
      vps2vpnAdvancedMode = advanced;
      loadAppLocalizations(locale);
      Intl.defaultLocale = intl;
    });
    vps2vpnUpstreamUi = vps2vpnAdvancedMode = false;
    loadAppLocalizations(const Locale('en'));
    c = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(c.dispose);
  });

  List<String> labels() => _labels(
    vpsTrayMenu(
      state: c.read(trayStateProvider),
      read: c.read,
      onShow: () {},
      onExit: () {},
    )!,
  );

  void start(List<Group> groups, {Mode mode = Mode.rule}) {
    c
        .read(patchClashConfigProvider.notifier)
        .update((s) => s.copyWith(mode: mode));
    c.read(groupsProvider.notifier).value = groups;
    c.read(runTimeProvider.notifier).value = 1;
  }

  test('the tray says Connect or Disconnect, like the window', () {
    expect(labels(), contains('Connect'));
    expect(labels(), isNot(contains('Close all connections')));
    start([]);
    expect(labels(), containsAll(['Disconnect', 'Close all connections']));
    expect(labels().first, 'Route unconfirmed');
  });

  test('a valid saved pick cannot mask the running line', () {
    start([_proxy]);
    final state = c.read(trayStateProvider);
    expect(state.groups.single.now, isEmpty);
    for (final saved in ['Osaka', vpsSmartGroupName]) {
      final menu = vpsTrayMenu(
        state: state.copyWith(selectedMap: {'Proxy': saved}),
        read: c.read,
        onShow: () {},
        onExit: () {},
      )!;
      expect(_labels(menu).first, 'Connected · Tokyo');
    }
    c.read(groupsProvider.notifier).value = [_proxy.copyWith(now: 'Osaka')];
    expect(labels().first, 'Connected · Osaka');
    c.read(excludeSSIDsProvider.notifier).value = ['Office'];
    c.read(currentSSIDProvider.notifier).value = 'Office';
    expect(labels().first, 'Paused');
    c.read(runTimeProvider.notifier).value = null;
    expect(labels().first, 'Not connected');
  });

  test('hidden global and nested live choices indicate direct or blocked', () {
    final global = _proxy.copyWith(name: 'GLOBAL', hidden: true, now: 'Proxy');
    start([global, _proxy], mode: Mode.global);
    expect(labels().first, 'Connected · Tokyo');
    void choose(String now) {
      c.read(groupsProvider.notifier).value = [
        global,
        _proxy.copyWith(now: now),
      ];
    }

    choose('DIRECT');
    expect(labels().first, 'Global · Direct');
    expect(
      vpsTrayTip(c.read(trayStateProvider), 'App', c.read),
      'App · Global · Direct',
    );
    for (final blocked in ['REJECT', 'REJECT-DROP']) {
      choose(blocked);
      expect(labels().first, 'Global · Traffic blocked');
    }
    for (final unresolved in ['', 'GLOBAL', 'PASS', 'COMPATIBLE']) {
      choose(unresolved);
      expect(labels().first, 'Route unconfirmed');
    }
    loadAppLocalizations(const Locale('zh'));
    choose('DIRECT');
    expect(labels().first, '全局 · 直连');
    choose('REJECT');
    expect(labels().first, '全局 · 流量被拦截');
  });

  test('the smart line keeps its friendly name and shows the live server', () {
    final smart = _proxy.copyWith(name: vpsSmartGroupName, hidden: true);
    final group = _proxy.copyWith(now: vpsSmartGroupName);
    start([group, smart]);
    expect(labels().first, 'Connected · Smart line · Tokyo');
    loadAppLocalizations(const Locale('zh'));
    c.read(groupsProvider.notifier).value = [
      group,
      smart.copyWith(now: 'Osaka'),
    ];
    expect(labels().first, '已连接 · 智能线路 · Osaka');
  });

  test('the tray offers no direct mode', () {
    final items = labels();
    expect(items, containsAll(['Rule mode', 'Global mode']));
    expect(items.where((l) => l.toLowerCase().contains('direct')), isEmpty);
  });

  test('advanced mode keeps the full menu', () {
    vps2vpnUpstreamUi = true;
    expect(
      vpsTrayMenu(
        state: c.read(trayStateProvider),
        read: <T>(_) => throw UnimplementedError(),
        onShow: () {},
        onExit: () {},
      ),
      isNull,
    );
  });
}
