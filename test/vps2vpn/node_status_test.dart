import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/node_status.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_profiles.dart';

Map<String, Object?> _me({Object? features, Object? nodes}) => {
  'name': 'Ann',
  'enabled': true,
  'features': ?features,
  'nodes': ?nodes,
};

const _osaka = {
  'id': 'a1b2c3d4',
  'group': 'Osaka',
  'names': ['Osaka Hysteria2', 'Osaka Reality', 'Osaka Reality IPv6'],
  'state': 'maintenance',
  'note': '今晚 23:00–23:30 换机房',
  'until': 1795012200,
};

const _tokyo = {
  'id': 'main',
  'group': 'Tokyo',
  'names': ['Tokyo Reality'],
  'state': 'congested',
  'note': '',
  'until': 0,
};

final _before = DateTime.utc(2026, 11, 1);

void main() {
  test('no status unless the panel turns node_status on', () {
    expect(VpsMember.fromJson(_me()).nodes, isNull);
    expect(
      VpsMember.fromJson(
        _me(features: {'node_status': false}, nodes: [_osaka]),
      ).nodes,
      isNull,
    );
    expect(
      VpsMember.fromJson(_me(features: {'node_status': true})).nodes,
      isNull,
    );
    expect(
      VpsMember.fromJson(_me(features: 'yes', nodes: [_osaka])).nodes,
      isNull,
    );
  });

  test('the panel names its servers down or crowded', () {
    final nodes = VpsMember.fromJson(
      _me(
        features: {'traffic_rank': false, 'node_status': true},
        nodes: [
          _osaka,
          _tokyo,
          'junk',
          {'state': 'ok'},
        ],
      ),
    ).nodes!;
    expect(nodes, hasLength(2));
    final osaka = nodes.first;
    expect(osaka.state, VpsNodeState.maintenance);
    expect(osaka.group, 'Osaka');
    expect(osaka.note, '今晚 23:00–23:30 换机房');
    expect(osaka.until!.millisecondsSinceEpoch, 1795012200 * 1000);
    expect(nodes.last.state, VpsNodeState.congested);
    expect(nodes.last.until, isNull);
    final unknown = VpsNodeStatus.fromJson({
      'names': ['X'],
      'state': 'on fire',
      'note': 'n' * 300,
    })!;
    expect(unknown.state, VpsNodeState.ok);
    expect(unknown.note, hasLength(100));
  });

  test('a line is matched by its whole name, IPv6 suffix and all', () {
    final nodes = [VpsNodeStatus.fromJson(_osaka)!];
    final byName = vpsNodeStatusByName(nodes);
    expect(byName['Osaka Reality IPv6']?.state, VpsNodeState.maintenance);
    expect(byName['Osaka Reality'], isNotNull);
    expect(byName['Osaka Reality IPv4'], isNull);
    expect(byName['Osak'], isNull);
    // The server's own group card carries it too, where its lines are folded.
    expect(byName['Osaka']?.state, VpsNodeState.maintenance);
  });

  test('down lines go to the Core last, crowded ones next to last', () {
    final container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(vpsNodeStatusProvider.notifier);
    final owner = container.read(vpsNodeStatusOwnerProvider);
    expect(
      notifier.set([
        VpsNodeStatus.fromJson(_osaka)!,
        VpsNodeStatus.fromJson(_tokyo)!,
        VpsNodeStatus.fromJson({
          'names': ['Seoul Reality'],
          'state': 'ok',
        })!,
      ], owner: owner, now: _before),
      isTrue,
    );
    final avoid = vpsLinesToAvoid(container.read(vpsNodeStatusProvider));
    expect(avoid.down, [
      'Osaka Hysteria2',
      'Osaka Reality',
      'Osaka Reality IPv6',
    ]);
    expect(avoid.busy, ['Tokyo Reality']);
    expect(
      notifier.set([
        VpsNodeStatus.fromJson(_osaka)!,
        VpsNodeStatus.fromJson(_tokyo)!,
      ], owner: owner, now: _before),
      isFalse,
      reason: 'the same word twice rebuilds nothing',
    );
    expect(notifier.set(const [], owner: owner, now: _before), isTrue);
  });

  test('a state with an end is over at that end (#311)', () {
    final container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(vpsNodeStatusProvider.notifier);
    final owner = container.read(vpsNodeStatusOwnerProvider);
    final nodes = [
      VpsNodeStatus.fromJson(_osaka, at: vpsPanelTime)!,
      VpsNodeStatus.fromJson(_tokyo, at: vpsPanelTime)!,
    ];
    final end = nodes.first.until!;
    expect(vpsNodeStatusNextEnd(nodes, _before), end);
    expect(notifier.set(nodes, owner: owner, now: _before), isTrue);
    expect(container.read(vpsNodeStatusProvider), hasLength(2));
    final after = end.add(const Duration(seconds: 1));
    expect(vpsNodeStatusNextEnd(nodes, after), isNull);
    expect(notifier.set(nodes, owner: owner, now: after), isTrue);
    expect(
      container.read(vpsNodeStatusProvider).map((n) => n.group),
      ['Tokyo'],
      reason: 'a state without an end stays until the panel says otherwise',
    );
  });

  test('the Core hears about the lines only when there are any', () {
    const quiet = CoreOptions(testUrl: 'test');
    expect(quiet.toJson().containsKey('vps2vpn-down-lines'), isFalse);
    const loud = CoreOptions(
      testUrl: 'test',
      downLines: ['Osaka Reality'],
      busyLines: ['Tokyo Reality'],
    );
    expect(loud.toJson()['vps2vpn-down-lines'], ['Osaka Reality']);
    expect(loud.toJson()['vps2vpn-busy-lines'], ['Tokyo Reality']);
  });
}
