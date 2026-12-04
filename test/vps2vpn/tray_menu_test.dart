import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/tray_menu.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rust_api/tray.dart';

TrayState _state({
  bool isStart = false,
  Mode mode = Mode.rule,
  List<Group> groups = const [],
  Map<String, String> selectedMap = const {},
}) => TrayState(
  mode: mode,
  port: 7890,
  autoLaunch: false,
  systemProxy: true,
  tunEnable: false,
  isStart: isStart,
  groups: groups,
  selectedMap: selectedMap,
  showTrayTitle: false,
  safeMode: false,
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
  setUp(() => vps2vpnUpstreamUi = false);
  tearDown(() => vps2vpnUpstreamUi = true);

  List<TrayMenuItem> menu(TrayState state) => vpsTrayMenu(
    state: state,
    read: <T>(p) => identical(p, updateDownloadStateProvider)
        ? null as T
        : throw UnimplementedError(),
    onShow: () {},
    onExit: () {},
  )!;

  test('the tray says Connect or Disconnect, like the window', () {
    expect(_labels(menu(_state())), contains('Connect'));
    expect(_labels(menu(_state(isStart: true))), contains('Disconnect'));
    expect(_labels(menu(_state(isStart: true))).first, 'Connected');
    expect(
      _labels(menu(_state(isStart: true))),
      contains('Close all connections'),
    );
    expect(_labels(menu(_state())), isNot(contains('Close all connections')));
  });

  test('the tray names the line that runs, not a pick the group dropped', () {
    const proxy = Group(
      type: GroupType.Selector,
      name: 'Proxy',
      now: 'Tokyo',
      all: [
        Proxy(name: 'Tokyo', type: 'Hysteria2'),
        Proxy(name: 'Osaka', type: 'Hysteria2'),
      ],
    );
    // The smart line was switched off: its saved pick is gone from the group.
    final stale = _labels(
      menu(
        _state(
          isStart: true,
          groups: const [proxy],
          selectedMap: const {'Proxy': vpsSmartGroupName},
        ),
      ),
    ).first;
    expect(stale, 'Connected · Tokyo');
    final picked = _labels(
      menu(
        _state(
          isStart: true,
          groups: const [proxy],
          selectedMap: const {'Proxy': 'Osaka'},
        ),
      ),
    ).first;
    expect(picked, 'Connected · Osaka');
  });

  test('the tray offers no direct mode', () {
    final labels = _labels(menu(_state()));
    expect(labels, containsAll(['Rule mode', 'Global mode']));
    expect(labels.where((l) => l.toLowerCase().contains('direct')), isEmpty);
  });

  test('advanced mode keeps the full menu', () {
    vps2vpnUpstreamUi = true;
    expect(
      vpsTrayMenu(
        state: _state(),
        read: <T>(_) => throw UnimplementedError(),
        onShow: () {},
        onExit: () {},
      ),
      isNull,
    );
  });
}
