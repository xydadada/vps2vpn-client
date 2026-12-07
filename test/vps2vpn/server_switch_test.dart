import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/server_switch.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Group _group(GroupType type, String name, String now) =>
    Group(type: type, name: name, now: now);

class _Seen extends Notifier<VpsSmartServerSeen> {
  @override
  VpsSmartServerSeen build() => (scope: 1, inUse: true, server: 'A');

  void set(VpsSmartServerSeen seen) => state = seen;
}

final _seen = NotifierProvider<_Seen, VpsSmartServerSeen>(_Seen.new);

void main() {
  test('the server is what the fallback nearest the line picked', () {
    final groups = [
      _group(GroupType.Fallback, vpsSmartGroupName, vpsCheapGroupName),
      _group(GroupType.Fallback, vpsCheapGroupName, '⚡ Tokyo'),
      _group(GroupType.URLTest, '⚡ Tokyo', 'Tokyo Reality'),
    ];
    expect(vpsSmartServer(groups), '⚡ Tokyo');
    expect(
      vpsSmartServer([
        _group(GroupType.Fallback, vpsSmartGroupName, 'SG · Reality'),
      ]),
      'SG · Reality',
    );
  });

  test('one server, a loop or a gap has no server to tell', () {
    expect(
      vpsSmartServer([
        _group(GroupType.URLTest, vpsSmartGroupName, 'Tokyo Reality'),
      ]),
      isNull,
    );
    expect(
      vpsSmartServer([
        _group(GroupType.Fallback, vpsSmartGroupName, 'X'),
        _group(GroupType.Fallback, 'X', vpsSmartGroupName),
      ]),
      isNull,
    );
    expect(
      vpsSmartServer([
        const Group(type: GroupType.Fallback, name: vpsSmartGroupName),
      ]),
      isNull,
    );
    expect(vpsSmartServer(const []), isNull);
  });

  test('a move on the smart line is told once', () {
    final watch = VpsServerWatch();
    expect(watch.see((scope: 1, inUse: true, server: 'A')), isNull);
    expect(watch.see((scope: 1, inUse: true, server: 'A')), isNull);
    expect(
      watch.see((scope: 1, inUse: true, server: 'B')),
      const VpsServerSwitch('A', 'B'),
    );
    expect(watch.see((scope: 1, inUse: true, server: 'B')), isNull);
  });

  test('a reload or a pause in between does not hide a move', () {
    final watch = VpsServerWatch();
    watch.see((scope: 1, inUse: true, server: 'A'));
    expect(watch.see((scope: 1, inUse: null, server: null)), isNull);
    expect(watch.see((scope: 1, inUse: true, server: null)), isNull);
    expect(
      watch.see((scope: 1, inUse: true, server: 'B')),
      const VpsServerSwitch('A', 'B'),
    );
  });

  test('another subscription, a hand pick or a new connection is no move', () {
    final watch = VpsServerWatch();
    watch.see((scope: 1, inUse: true, server: 'A'));
    expect(watch.see((scope: 2, inUse: true, server: 'B')), isNull);
    expect(watch.see((scope: 2, inUse: false, server: null)), isNull);
    expect(watch.see((scope: 2, inUse: true, server: 'C')), isNull);
    expect(watch.see((scope: 2, inUse: true, server: 'C')), isNull);
  });

  test('the notice stays until dismissed or the smart line is left', () {
    final container = ProviderContainer(
      overrides: [
        vpsSmartServerSeenProvider.overrideWith((ref) => ref.watch(_seen)),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(vpsServerSwitchProvider, (_, _) {});
    addTearDown(sub.close);
    final seen = container.read(_seen.notifier);
    expect(sub.read(), isNull);

    seen.set((scope: 1, inUse: true, server: 'B'));
    expect(sub.read(), const VpsServerSwitch('A', 'B'));
    seen.set((scope: 1, inUse: null, server: null));
    expect(sub.read(), const VpsServerSwitch('A', 'B'));
    container.read(vpsServerSwitchProvider.notifier).dismiss();
    expect(sub.read(), isNull);

    seen.set((scope: 1, inUse: true, server: 'C'));
    expect(sub.read(), const VpsServerSwitch('B', 'C'));
    seen.set((scope: 1, inUse: false, server: null));
    expect(sub.read(), isNull);
  });
}
