// vps2vpn "Servers": pick the line you use, see how fast each one answers.

import 'dart:math';

import 'package:collection/collection.dart'
    show ListExtensions, UnorderedIterableEquality;
import 'package:fl_clash/common/compute.dart'
    show computeRealSelectedProxyState;
import 'package:fl_clash/common/context.dart';
import 'package:fl_clash/common/dialog.dart' show dialogs;
import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/common/string.dart' show StringNullExt;
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/selection_sheet.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/nested_sheet.dart';
import 'package:fl_clash/vps2vpn/account.dart' show vpsDateTimeText;
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/node_status.dart';
import 'package:fl_clash/vps2vpn/profile_health.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:flutter/foundation.dart'
    show listEquals, mapEquals, visibleForTesting;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart'
    show BannerLevel, PopupAnchor, PopupMenu, PopupMenuItem, Tooltip;

/// Protocol names a non-expert can read.
String protocolLabel(BuildContext context, String type) {
  final t = type.toLowerCase();
  return switch (t) {
    'hysteria2' => 'Hysteria2',
    'hysteria' => 'Hysteria',
    'vless' => 'VLESS',
    'tuic' => 'TUIC',
    'trojan' => 'Trojan',
    'vmess' => 'VMess',
    'ss' || 'shadowsocks' => 'Shadowsocks',
    'anytls' => 'AnyTLS',
    'wireguard' => 'WireGuard',
    'ssr' => 'ShadowsocksR',
    'snell' => 'Snell',
    'mieru' => 'Mieru',
    'ssh' => 'SSH',
    'http' => 'HTTP',
    'socks5' => 'SOCKS5',
    'direct' => tr(context, '直连', 'Direct'),
    'reject' => tr(context, '拦截', 'Block'),
    'selector' => tr(context, '手动选择', 'Manual'),
    'urltest' => tr(context, '自动测速', 'URL test'),
    'fallback' => tr(context, '故障转移', 'Fallback'),
    'loadbalance' => tr(context, '负载均衡', 'Balanced'),
    _ => type,
  };
}

const _protocolWords = {
  'hysteria2': {'HYSTERIA2', 'HY2', 'HYSTERIA'},
  'hysteria': {'HYSTERIA', 'HY'},
  'vless': {'VLESS', 'REALITY'},
  'tuic': {'TUIC'},
  'trojan': {'TROJAN'},
  'vmess': {'VMESS'},
  'ss': {'SS', 'SHADOWSOCKS'},
  'shadowsocks': {'SS', 'SHADOWSOCKS'},
  'ssr': {'SSR', 'SHADOWSOCKSR'},
  'anytls': {'ANYTLS'},
  'wireguard': {'WIREGUARD', 'WG'},
  'snell': {'SNELL'},
  'mieru': {'MIERU'},
  'ssh': {'SSH'},
  'http': {'HTTP', 'HTTPS'},
  'socks5': {'SOCKS5', 'SOCKS'},
};

final _nonAlnum = RegExp('[^A-Z0-9]+');

/// Whether a node's name already says its protocol ("SG · Hysteria2",
/// "JP Reality").
bool vpsNameSaysProtocol(String name, String type) {
  final words = _protocolWords[type.toLowerCase()];
  return words != null &&
      name.toUpperCase().split(_nonAlnum).any(words.contains);
}

class VpsServersPage extends ConsumerStatefulWidget {
  const VpsServersPage({super.key});

  @override
  ConsumerState<VpsServersPage> createState() => _VpsServersPageState();
}

class _TestMembers {
  const _TestMembers(this.proxies);

  final List<Proxy> proxies;
  static const _equality = UnorderedIterableEquality<Proxy>();

  @override
  bool operator ==(Object other) =>
      other is _TestMembers &&
      (identical(proxies, other.proxies) ||
          _equality.equals(proxies, other.proxies));

  @override
  int get hashCode => _equality.hash(proxies);
}

typedef _TestScope = ({
  GroupProfileKey profile,
  String group,
  String url,
  _TestMembers members,
});

typedef _GroupRun = ({_TestScope scope, Object? token});

class _NodeTests extends Notifier<Map<String, _GroupRun>> {
  @override
  Map<String, _GroupRun> build() {
    ref.watch(currentProfileProvider.select(groupProfileKey));
    return const {};
  }

  Future<bool> run(
    _TestScope scope,
    Group group, {
    bool manual = false,
    bool visible = false,
  }) async {
    final previous = state[scope.group];
    if (previous?.scope == scope && (!manual || previous?.token != null)) {
      return false;
    }
    final token = Object();
    state = {...state, scope.group: (scope: scope, token: token)};
    try {
      final action = ref.read(proxiesActionProvider.notifier);
      if (visible) {
        await action.delayTestVisibleGroup(group);
      } else {
        await action.delayTest(group.all, group.testUrl);
      }
    } finally {
      if (ref.mounted && state[scope.group]?.token == token) {
        state = {...state, scope.group: (scope: scope, token: null)};
      }
    }
    return true;
  }
}

final _nodeTests = NotifierProvider<_NodeTests, Map<String, _GroupRun>>(
  _NodeTests.new,
);

final _members = Expando<_TestMembers>();

GroupProfileKey? _publishedFor(List<Group> groups) =>
    groups is ProfileGroups ? groups.profile : null;

_TestScope? _watchTestScope(WidgetRef ref, Group group) {
  final profile = ref.watch(currentProfileProvider.select(groupProfileKey));
  final owner = ref.watch(groupsProvider.select(_publishedFor));
  if (owner != null && owner != profile) return null;
  return (
    profile: profile,
    group: group.name,
    members: _members[group] ??= _TestMembers(group.all),
    url: ref.watch(realTestUrlProvider(group.testUrl)),
  );
}

bool _matchesTest(WidgetRef ref, Group group, _TestScope scope) =>
    groupProfileKey(ref.read(currentProfileProvider)) == scope.profile &&
    ref.read(realTestUrlProvider(group.testUrl)) == scope.url &&
    ref.read(currentGroupsStateProvider).value.getGroup(scope.group) == group;

void _scheduleAutoTest(
  WidgetRef ref,
  Group group,
  _TestScope scope, {
  bool Function()? isCurrent,
}) {
  if (ref.read(_nodeTests)[scope.group]?.scope == scope) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!ref.context.mounted ||
        isCurrent?.call() == false ||
        !_matchesTest(ref, group, scope)) {
      return;
    }
    ref.read(_nodeTests.notifier).run(scope, group, visible: isCurrent != null);
  });
}

/// Speed-tests [group] once per profile, membership and test URL.
void vpsAutoTestOnce(WidgetRef ref, Group group) {
  if (group.name.isEmpty || group.all.isEmpty) return;
  final scope = _watchTestScope(ref, group);
  if (scope != null) _scheduleAutoTest(ref, group, scope);
}

/// Remembered for the whole app session, like the selected tab.
final _byLatency = ValueNotifier<bool>(true);

/// Per node: whether Claude and ChatGPT both open through it, from the last
/// "Test AI" this session.
final _aiOk = ValueNotifier<Map<String, bool>>(const {});
GroupProfileKey? _aiOkProfile;

/// Sort key: answered lines by latency, then untested, then timeouts.
int _rank(int? d) => switch (d) {
  null || 0 => 1 << 20,
  < 0 => 1 << 21,
  final v => v,
};

bool _isPinned(String name) =>
    name == vpsSmartGroupName || name == vpsAIGroupName;

bool _isGroupType(String type) => const {
  'selector',
  'urltest',
  'fallback',
  'loadbalance',
  'relay',
}.contains(type.toLowerCase());

/// Server groups listed beside their own lines, and those lines: a group
/// over lines alone that shares none with a smaller one (not "auto").
@visibleForTesting
({Set<String> servers, Set<String> folded}) vpsFoldedLines(
  List<Group> groups,
  Group group, {
  String? selected,
}) {
  final listed = {for (final proxy in group.all) proxy.name};
  final candidates = <(String, Set<String>)>[];
  for (final proxy in group.all) {
    final inner = groups.getGroup(proxy.name);
    if (inner == null || _isPinned(proxy.name) || inner.all.length < 2) {
      continue;
    }
    if (inner.all.any((line) => _isGroupType(line.type))) continue;
    final lines = {for (final line in inner.all) line.name};
    if (lines.every(listed.contains)) candidates.add((proxy.name, lines));
  }
  candidates.sort((a, b) => a.$2.length.compareTo(b.$2.length));
  final servers = <String>{};
  final folded = <String>{};
  for (final (name, lines) in candidates) {
    if (lines.any(folded.contains)) continue;
    servers.add(name);
    folded.addAll(lines);
  }
  if (servers.length < 2) return (servers: const {}, folded: const {});
  return (servers: servers, folded: folded..remove(selected));
}

/// What a card on the nodes page is, in the order the page lists them.
enum VpsNodeKind { auto, follow, node, builtin }

/// Sorts the members of [group] by what choosing them means.
@visibleForTesting
Map<String, VpsNodeKind> vpsNodeKinds(List<Group> groups, Group group) {
  final lines = <(String, Set<String>)>[];
  for (final proxy in group.all) {
    final inner = groups.getGroup(proxy.name);
    if (inner == null || _isPinned(proxy.name) || inner.all.isEmpty) continue;
    if (inner.all.any((line) => _isGroupType(line.type))) continue;
    lines.add((proxy.name, {for (final line in inner.all) line.name}));
  }
  lines.sort((a, b) => a.$2.length.compareTo(b.$2.length));
  final places = <String>{};
  final taken = <String>{};
  for (final (name, members) in lines) {
    if (members.any(taken.contains)) continue;
    places.add(name);
    taken.addAll(members);
  }
  // One group over lines that are listed too is their "auto", not a place.
  if (places.length == 1 && group.all.any((x) => taken.contains(x.name))) {
    places.clear();
  }
  return {
    for (final proxy in group.all)
      proxy.name: vpsBuiltinOutbound(proxy.name)
          ? VpsNodeKind.builtin
          : _isPinned(proxy.name)
          ? VpsNodeKind.auto
          : places.contains(proxy.name) || groups.getGroup(proxy.name) == null
          ? VpsNodeKind.node
          : proxy.type.toLowerCase() == 'selector'
          ? VpsNodeKind.follow
          : VpsNodeKind.auto,
  };
}

/// The groups that choose a line, and those that route some sites: a group
/// the main one does not lead to is only reached through a rule.
@visibleForTesting
({List<String> lines, List<String> rules}) vpsGroupRoles(
  List<Group> groups,
  Group? main,
) {
  final offered = <String>{};
  void offer(Group? group) {
    for (final proxy in group?.all ?? const <Proxy>[]) {
      if (offered.add(proxy.name)) offer(groups.getGroup(proxy.name));
    }
  }

  offer(main);
  bool picks(Group g) =>
      main == null ||
      g.name == main.name ||
      _isPinned(g.name) ||
      offered.contains(g.name);
  return (
    lines: [
      ?main?.name,
      for (final pinned in const [true, false])
        for (final g in groups)
          if (picks(g) && g.name != main?.name && _isPinned(g.name) == pinned)
            g.name,
    ],
    rules: [
      for (final g in groups)
        if (!picks(g)) g.name,
    ],
  );
}

class _NodeDelays {
  const _NodeDelays(this.values);
  final Map<String, int?> values;

  @override
  bool operator ==(Object other) =>
      other is _NodeDelays && mapEquals(values, other.values);

  @override
  int get hashCode => Object.hashAllUnordered(
    values.entries.map((e) => Object.hash(e.key, e.value)),
  );
}

int? Function(String, DelayMap) _delayLookup(
  Group group,
  String url,
  List<Group> groups,
  Map<String, String> selected,
) {
  final targets = <String, (String, String)>{};
  for (final proxy in group.all) {
    if (groups.getGroup(proxy.name) == null) continue;
    final state = computeRealSelectedProxyState(
      proxy.name,
      groups: groups,
      selectedMap: selected,
    );
    targets[proxy.name] = (
      state.testUrl.takeFirstValid([url]),
      state.proxyName,
    );
  }
  return (name, samples) {
    final target = targets[name];
    if (target == null) return samples[url]?[name];
    return samples[target.$1]?[target.$2];
  };
}

class _VpsServersPageState extends ConsumerState<VpsServersPage> {
  String? _groupName;
  _TestScope? _testScope;
  var _testEpoch = 0;
  bool _testing = false;

  // Cards hold their places while delays come in (#398): a run keeps the
  // order it started with and sorts once at the end, and a node being
  // retested ranks by its last result instead of dropping to the bottom.
  List<String> _shownOrder = const [];
  final _settled = <String, int>{};
  bool _testingAi = false;
  var _aiRun = 0;

  void _aiChanged() => setState(() {});

  @override
  void initState() {
    super.initState();
    _aiOk.addListener(_aiChanged);
  }

  @override
  void dispose() {
    _aiOk.removeListener(_aiChanged);
    super.dispose();
  }

  void _cancelAi() {
    _aiRun++;
    if (_testingAi) setState(() => _testingAi = false);
  }

  Future<void> _testAi(Group group) async {
    if (_testingAi || !ref.read(isStartProvider)) return;
    setState(() => _testingAi = true);
    final run = ++_aiRun;
    final key = groupProfileKey(ref.read(currentProfileProvider));
    bool isCurrent() =>
        mounted &&
        run == _aiRun &&
        key == groupProfileKey(ref.read(currentProfileProvider)) &&
        ref.read(isStartProvider);
    if (_aiOkProfile != key) {
      _aiOkProfile = key;
      _aiOk.value = const {};
    }
    final core = ref.read(coreHandlerProvider);
    final folded = vpsFoldedLines(
      ref.read(currentGroupsStateProvider).value,
      group,
    ).folded;
    final names = [
      for (final proxy in group.all)
        if (!_isPinned(proxy.name) &&
            !vpsBuiltinOutbound(proxy.name) &&
            !folded.contains(proxy.name))
          proxy.name,
    ];
    _aiOk.value = {
      for (final e in _aiOk.value.entries)
        if (!names.contains(e.key)) e.key: e.value,
    };
    try {
      for (var i = 0; i < names.length; i += 3) {
        if (!isCurrent()) return;
        await Future.wait([
          for (final name in names.skip(i).take(3))
            checkServices(
              core,
              proxyName: name,
              targets: const [ServiceTarget.claude, ServiceTarget.chatgpt],
            ).then<void>(
              (checks) {
                if (!isCurrent()) return;
                _aiOk.value = {
                  ..._aiOk.value,
                  name:
                      checks.values.length == 2 &&
                      checks.values.every(
                        (c) => c.status == ServiceProbeStatus.available,
                      ),
                };
              },
              onError: (Object _) {
                if (isCurrent()) {
                  _aiOk.value = {..._aiOk.value, name: false};
                }
              },
            ),
        ]);
      }
    } finally {
      if (mounted && run == _aiRun) setState(() => _testingAi = false);
    }
  }

  void _autoTest(Group group) {
    final scope = group.name.isEmpty || group.all.isEmpty
        ? null
        : _watchTestScope(ref, group);
    if (_testScope != scope) {
      _testScope = scope;
      _testEpoch++;
      _shownOrder = const [];
      _settled.clear();
    }
    _testing =
        scope != null &&
        ref.watch(
          _nodeTests.select((tests) {
            final run = tests[scope.group];
            return run?.scope == scope && run?.token != null;
          }),
        );
    if (scope == null || _testing) return;
    final epoch = _testEpoch;
    _scheduleAutoTest(ref, group, scope, isCurrent: () => _testEpoch == epoch);
  }

  Future<void> _test(Group group) async {
    final scope = _testScope;
    if (_testing || scope == null || !_matchesTest(ref, group, scope)) return;
    final epoch = _testEpoch;
    final started = await ref
        .read(_nodeTests.notifier)
        .run(scope, group, visible: true, manual: true);
    if (started &&
        mounted &&
        epoch == _testEpoch &&
        _matchesTest(ref, group, scope)) {
      _tellTested(group);
    }
  }

  void _tellTested(Group group) {
    // Servers only: the smart line and other groups answer with one of
    // their members' delays, so counting them would count a server twice.
    // A group made only of groups (regions, say) counts those instead.
    final fold = vpsFoldedLines(
      ref.read(currentGroupsStateProvider).value,
      group,
      selected: ref.read(selectedProxyNameProvider(group.name)),
    );
    final choices = [
      for (final proxy in group.all)
        if (!vpsBuiltinOutbound(proxy.name) &&
            !_isPinned(proxy.name) &&
            !fold.folded.contains(proxy.name))
          proxy,
    ];
    final servers = [
      for (final proxy in choices)
        if (!_isGroupType(proxy.type) || fold.servers.contains(proxy.name))
          proxy,
    ];
    final nodes = servers.isEmpty ? choices : servers;
    final lookup = _delayLookup(
      group,
      ref.read(realTestUrlProvider(group.testUrl)),
      ref.read(groupsProvider),
      ref.read(selectedMapProvider),
    );
    final samples = ref.read(delayDataSourceProvider);
    final ok = nodes
        .where((proxy) => (lookup(proxy.name, samples) ?? 0) > 0)
        .length;
    dialogs.showBanner(
      tr(
        context,
        '测速完成：${nodes.length} 个节点里 $ok 个能用',
        'Tested: $ok of ${nodes.length} nodes answer',
      ),
      level: ok > 0 ? BannerLevel.success : BannerLevel.warning,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(currentProfileProvider.select(groupProfileKey), (_, _) {
      _cancelAi();
    });
    ref.listen(isStartProvider, (_, running) {
      if (!running) _cancelAi();
    });
    ref.listen(patchClashConfigProvider.select((s) => s.mode), (_, next) {
      _groupName = next == Mode.global ? 'GLOBAL' : null;
    });
    final mode = ref.watch(patchClashConfigProvider.select((s) => s.mode));
    final groups = ref
        .watch(currentGroupsStateProvider)
        .value
        .where(
          (g) =>
              g.hidden != true || (mode == Mode.global && g.name == 'GLOBAL'),
        )
        .toList();
    final hasProfile = ref.watch(profilesProvider.select((s) => s.isNotEmpty));
    final fallback = mainGroup(groups, mode: mode);
    final group = groups.firstWhere(
      (g) => g.name == _groupName,
      orElse: () => fallback ?? const Group(type: GroupType.Selector, name: ''),
    );

    if (groups.isEmpty) {
      _autoTest(group);
      return VpsPage(
        title: tr(context, '节点', 'Nodes'),
        subtitle: tr(context, '订阅中的全部节点', 'Every node in your subscription'),
        children: [
          VpsEmptyCard(
            icon: VpsIcon.servers,
            title: hasProfile
                ? tr(context, '暂无可选节点', 'No nodes to choose')
                : tr(context, '未导入订阅', 'No subscription yet'),
            text: hasProfile
                ? tr(
                    context,
                    '订阅里暂时没有可选的节点。可以到「设置」里的「订阅」更新；仍然没有时，请向管理员确认。',
                    'The subscription has no nodes to choose yet. Update '
                        'it under Subscriptions in Settings; if none appear, '
                        'check with the admin.',
                  )
                : tr(
                    context,
                    '导入订阅后，节点会显示在这里',
                    'Import a subscription and its nodes show up here',
                  ),
            action: hasProfile
                ? null
                : VpsButton(
                    label: tr(context, '导入订阅', 'Import'),
                    icon: VpsIcon.plus,
                    filled: true,
                    onTap: () => vpsTab.value = vpsTabSubs,
                  ),
          ),
        ],
      );
    }

    final selected = ref.watch(selectedProxyNameProvider(group.name));
    final selectable = group.type == GroupType.Selector;
    final allGroups = ref.watch(currentGroupsStateProvider).value;
    final (:servers, :folded) = vpsFoldedLines(
      allGroups,
      group,
      selected: selected,
    );
    final shown = [
      for (final proxy in group.all)
        if (!folded.contains(proxy.name)) proxy,
    ];
    _autoTest(group);
    final byLatency = _byLatency.value;
    final profileKey = groupProfileKey(ref.watch(currentProfileProvider));
    final aiOk = _aiOkProfile == profileKey
        ? _aiOk.value
        : const <String, bool>{};
    final lookup = _delayLookup(
      group,
      ref.watch(realTestUrlProvider(group.testUrl)),
      ref.watch(groupsProvider),
      ref.watch(selectedMapProvider),
    );
    final status = ref.watch(vpsNodeStatusIndexProvider);
    final eligible = [
      for (final proxy in shown)
        if (!_isPinned(proxy.name) &&
            !vpsBuiltinOutbound(proxy.name) &&
            (!_isGroupType(proxy.type) || servers.contains(proxy.name)) &&
            status[proxy.name]?.state != VpsNodeState.maintenance)
          proxy.name,
    ];
    (String?, String?) recommendations(DelayMap samples) {
      String? fastest, bestForAi;
      var best = 1 << 30;
      var bestAi = best;
      for (final name in eligible) {
        final d = lookup(name, samples);
        if (d == null || d <= 0) continue;
        if (d < best) {
          best = d;
          fastest = name;
        }
        if (d < bestAi && aiOk[name] == true) {
          bestAi = d;
          bestForAi = name;
        }
      }
      return (fastest, bestForAi);
    }

    final (fastest, bestForAi) = ref.watch(
      delayDataSourceProvider.select(recommendations),
    );
    _NodeDelays snapshot(DelayMap samples) => _NodeDelays({
      for (final proxy in group.all) proxy.name: lookup(proxy.name, samples),
    });
    // Cards update independently. When the order is held only a new
    // recommendation needs to rebuild the page.
    final delays = _testing
        ? snapshot(ref.read(delayDataSourceProvider)).values
        : ref.watch(delayDataSourceProvider.select(snapshot)).values;
    final proxies = [...shown];
    int standing(String name) => switch (status[name]?.state) {
      VpsNodeState.maintenance => 2,
      VpsNodeState.congested => 1,
      _ => 0,
    };
    if (!byLatency && status.isNotEmpty) {
      final order = {for (final (i, x) in proxies.indexed) x.name: i};
      proxies.sort((a, b) {
        final c = standing(a.name).compareTo(standing(b.name));
        return c != 0 ? c : order[a.name]!.compareTo(order[b.name]!);
      });
    }
    _settled.removeWhere((name, _) => delays[name] == null);
    for (final MapEntry(:key, :value) in delays.entries) {
      if (value != null && value != 0) _settled[key] = value;
    }
    int? settled(String name) => switch (delays[name]) {
      0 => _settled[name] ?? 0,
      final d => d,
    };
    if (byLatency) {
      // Stable sort keeps the subscription order among equals; the smart and
      // AI lines stay on top because they are choices, not servers.
      final order = {for (final (i, x) in proxies.indexed) x.name: i};
      proxies.sort((a, b) {
        final pa = _isPinned(a.name) ? 0 : 1;
        final pb = _isPinned(b.name) ? 0 : 1;
        if (pa != pb) return pa - pb;
        final s = standing(a.name).compareTo(standing(b.name));
        if (s != 0) return s;
        final c = _rank(settled(a.name)).compareTo(_rank(settled(b.name)));
        return c != 0 ? c : order[a.name]!.compareTo(order[b.name]!);
      });
    }
    final held = _shownOrder;
    if (_testing && held.isNotEmpty) {
      final at = {for (final (i, name) in held.indexed) name: i};
      final order = {for (final (i, x) in proxies.indexed) x.name: i};
      proxies.sort((a, b) {
        final c = (at[a.name] ?? held.length).compareTo(
          at[b.name] ?? held.length,
        );
        return c != 0 ? c : order[a.name]!.compareTo(order[b.name]!);
      });
    }
    final kinds = vpsNodeKinds(allGroups, group);
    final sections = [
      for (final kind in VpsNodeKind.values)
        if (proxies.where((x) => kinds[x.name] == kind).toList() case final list
            when list.isNotEmpty)
          (kind, list),
    ];
    _shownOrder = [
      for (final (_, list) in sections)
        for (final proxy in list) proxy.name,
    ];
    // Asked for on every row built, so kept per column count.
    final laid = <int, List<(VpsNodeKind?, List<Proxy>)>>{};
    List<(VpsNodeKind?, List<Proxy>)> rowsOf(int cols) => laid[cols] ??= [
      for (final (kind, list) in sections) ...[
        if (sections.length > 1) (kind, const []),
        for (final row in list.slices(cols)) (null, row),
      ],
    ];
    final titleSize = MediaQuery.textScalerOf(context).scale(14);
    return VpsPage(
      title: tr(context, '节点', 'Nodes'),
      subtitle: selectable
          ? tr(
              context,
              '点击切换节点 · 延迟为打开测试网址的往返时间',
              '${vpsClick(start: true)} to switch · latency '
                  'to a test page',
            )
          : tr(
              context,
              '这条线路会自动挑选节点，不需要手动切换',
              'This line picks a node by itself; nothing to switch',
            ),
      action: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          VpsButton(
            label: _testingAi
                ? tr(context, '测 AI 中…', 'Testing AI…')
                : tr(context, '测 AI', 'Test AI'),
            icon: VpsIcon.sparkle,
            onTap: _testingAi || !ref.watch(isStartProvider)
                ? null
                : () => _testAi(group),
          ),
          VpsButton(
            label: _testing
                ? tr(context, '测速中…', 'Testing…')
                : tr(context, '测速', 'Test'),
            icon: VpsIcon.bolt,
            onTap: _testing || _testScope == null ? null : () => _test(group),
          ),
        ],
      ),
      // Rows of one to three cards, built as they scroll into view: a big
      // subscription no longer mounts every card at once (#197).
      lazy: (
        count: (width) {
          final cols = vpsNodeColumns(width, titleSize: titleSize);
          return rowsOf(cols).length;
        },
        builder: (context, row, width) {
          final cols = vpsNodeColumns(width, titleSize: titleSize);
          final w = (width - 12 * (cols - 1)) / cols;
          final rows = rowsOf(cols);
          final (kind, cards) = rows[row];
          if (kind != null) {
            return Padding(
              padding: EdgeInsets.only(top: row == 0 ? 0 : 14),
              child: VpsSectionTitle(_kindLabel(context, kind)),
            );
          }
          final first = row == 0 || rows[row - 1].$1 != null;
          return Padding(
            padding: EdgeInsets.only(top: first ? 0 : 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                for (final proxy in cards)
                  SizedBox(
                    key: ValueKey(proxy.name),
                    width: w,
                    child: _ProxyCard(
                      proxy: proxy,
                      testUrl: group.testUrl,
                      fastest: proxy.name == fastest,
                      ai: aiOk[proxy.name],
                      bestForAi: proxy.name == bestForAi,
                      selected: proxy.name == selected,
                      onTap: selectable
                          ? () => ref
                                .read(proxiesActionProvider.notifier)
                                .changeProxy(
                                  groupName: group.name,
                                  proxyName: proxy.name,
                                )
                          : null,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final sort = _SortPill(
              byLatency: byLatency,
              onChanged: (v) => setState(() => _byLatency.value = v),
            );
            if (groups.length == 1) {
              return Align(alignment: Alignment.centerRight, child: sort);
            }
            final roles = vpsGroupRoles(groups, fallback);
            final tabs = _GroupTabs(
              key: ValueKey((profileKey, mode)),
              lines: roles.lines,
              rules: roles.rules,
              selected: group.name,
              onSelect: (name) => setState(() => _groupName = name),
            );
            if (constraints.maxWidth <
                MediaQuery.textScalerOf(context).scale(13.5) * 21) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  tabs,
                  const SizedBox(height: 8),
                  Align(alignment: Alignment.centerRight, child: sort),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: tabs),
                const SizedBox(width: 12),
                sort,
              ],
            );
          },
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

String _kindLabel(BuildContext context, VpsNodeKind kind) => switch (kind) {
  VpsNodeKind.auto => tr(context, '自动', 'Automatic'),
  VpsNodeKind.follow => tr(context, '跟随分组', 'Follow a group'),
  VpsNodeKind.node => tr(context, '节点', 'Nodes'),
  VpsNodeKind.builtin => tr(context, '不走节点', 'Without a node'),
};

/// Cards per row for a content column [width] wide.
int vpsNodeColumns(double width, {double titleSize = 14}) {
  // Keep room for about ten full-width characters as text gets larger.
  final extra = max(0.0, titleSize - 14) * 10;
  return width >= 820 + 3 * extra ? 3 : (width >= 520 + 2 * extra ? 2 : 1);
}

class _SortPill extends StatelessWidget {
  const _SortPill({required this.byLatency, required this.onChanged});

  final bool byLatency;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final latency = tr(context, '延迟从低到高', 'Fastest first');
    final listed = tr(context, '订阅原顺序', 'As subscribed');
    return PopupAnchor(
      targetBuilder: (open) => VpsPressable(
        onTap: open,
        semanticLabel: tr(context, '排序', 'Sort'),
        radius: VpsRadius.pill,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 6, 9, 6),
          decoration: ShapeDecoration(
            color: p.track,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VpsRadius.pill),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  byLatency ? latency : listed,
                  style: vpsText(
                    p,
                    size: 12.5,
                    weight: FontWeight.w500,
                    color: p.soft,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              RotatedBox(
                quarterTurns: 1,
                child: VpsIconView(VpsIcon.chevron, size: 13, color: p.muted),
              ),
            ],
          ),
        ),
      ),
      popupBuilder: (_) => PopupMenu(
        items: [
          PopupMenuItem(
            label: latency,
            checked: byLatency,
            onPressed: () => onChanged(true),
          ),
          PopupMenuItem(
            label: listed,
            checked: !byLatency,
            onPressed: () => onChanged(false),
          ),
        ],
      ),
    );
  }
}

/// The groups, those that choose a line apart from those that route sites. A
/// picker replaces the tabs when a label could be clipped.
class _GroupTabs extends StatelessWidget {
  const _GroupTabs({
    super.key,
    required this.lines,
    required this.rules,
    required this.selected,
    required this.onSelect,
  });

  final List<String> lines;
  final List<String> rules;
  final String selected;
  final ValueChanged<String> onSelect;

  List<(String, List<String>)> _sections(BuildContext context) => [
    if (lines.isNotEmpty) (tr(context, '选线路', 'Lines'), lines),
    if (rules.isNotEmpty) (tr(context, '按网站', 'By site'), rules),
  ];

  Future<void> _pick(BuildContext context) async {
    final sections = _sections(context);
    final name = await showNestedSheet<String>(
      context,
      builder: (context) => SelectionSheet<String>(
        title: context.appLocalizations.proxyGroup,
        sections: [
          for (final (label, names) in sections)
            SelectionSection(
              label: sections.length > 1 ? label : null,
              items: names,
              subtitleBuilder: (context, n) =>
                  vpsGroupLabel(context, n) == n ? null : n,
            ),
        ],
        labelBuilder: (n) => vpsGroupLabel(context, n),
        titleBuilder: (n, _) => Text(vpsGroupLabel(context, n)),
        selectedOf: (_) => selected,
        onSelected: (n) => Navigator.of(context).pop(n),
      ),
    );
    if (context.mounted &&
        name != null &&
        (lines.contains(name) || rules.contains(name))) {
      onSelect(name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    double widthOf(String text, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textScaler: scaler,
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final sections = _sections(context);
    final titled = sections.length > 1;
    final titleStyle = vpsText(p, size: 12.5, color: p.muted);
    final titleWidth = !titled
        ? 0.0
        : sections.map((s) => widthOf(s.$1, titleStyle)).reduce(max) + 12;
    return LayoutBuilder(
      builder: (context, c) {
        Widget picker() => _GroupTab(
          label: vpsGroupLabel(context, selected),
          tooltip: selected,
          selected: true,
          picker: true,
          onTap: () => _pick(context),
        );
        if (c.maxWidth < 22 * scaler.scale(13.5)) return picker();
        final tabStyle = vpsText(p, size: 13.5, weight: FontWeight.w600);
        final rows = <Widget>[];
        for (final (title, names) in sections) {
          final labels = [for (final n in names) vpsGroupLabel(context, n)];
          final widths = [for (final l in labels) widthOf(l, tabStyle) + 30];
          if (widths.any((w) => w > c.maxWidth - titleWidth)) return picker();
          final tabs = _TabRow(
            names: names,
            labels: labels,
            widths: widths,
            selected: selected,
            onSelect: onSelect,
          );
          rows.add(
            !titled
                ? tabs
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: titleWidth,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            title,
                            strutStyle: vpsStrut(13.5),
                            style: titleStyle,
                          ),
                        ),
                      ),
                      Expanded(child: tabs),
                    ],
                  ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: rows,
        );
      },
    );
  }
}

/// One set of tabs: wraps up to two rows, then scrolls sideways to the
/// selected one.
class _TabRow extends StatefulWidget {
  const _TabRow({
    required this.names,
    required this.labels,
    required this.widths,
    required this.selected,
    required this.onSelect,
  });

  final List<String> names;
  final List<String> labels;
  final List<double> widths;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  State<_TabRow> createState() => _TabRowState();
}

class _TabRowState extends State<_TabRow> {
  static const _gap = 8.0;
  static const _maxRows = 2;
  final _scroll = ScrollController();
  final _selectedKey = GlobalKey();
  var _fadeStart = false;
  var _fadeEnd = false;
  double? _layoutWidth;
  var _revealPending = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_edges);
    _reveal();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reveal();
  }

  @override
  void didUpdateWidget(_TabRow old) {
    super.didUpdateWidget(old);
    if (old.selected != widget.selected ||
        !listEquals(old.names, widget.names)) {
      _reveal();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _reveal() {
    if (_revealPending) return;
    _revealPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealPending = false;
      final target = _selectedKey.currentContext;
      if (!mounted || target == null || !_scroll.hasClients) return;
      _scroll.position.ensureVisible(
        target.findRenderObject()!,
        alignment: 0.5,
        duration: VpsMotion.medium,
        curve: VpsMotion.settle,
      );
      _edges();
    });
  }

  void _edges() {
    if (!mounted || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final start = pos.pixels > 1;
    final end = pos.pixels < pos.maxScrollExtent - 1;
    if (start != _fadeStart || end != _fadeEnd) {
      setState(() {
        _fadeStart = start;
        _fadeEnd = end;
      });
    }
  }

  /// Rows a greedy wrap of [widths] takes in [max].
  static int _rows(List<double> widths, double max) {
    var rows = 1;
    var line = 0.0;
    for (final w in widths) {
      final next = line == 0 ? w : line + _gap + w;
      if (next > max && line > 0) {
        rows++;
        line = w;
      } else {
        line = next;
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        if (_layoutWidth != c.maxWidth) {
          _layoutWidth = c.maxWidth;
          _reveal();
        }
        Widget tab(int i) => _GroupTab(
          key: widget.names[i] == widget.selected ? _selectedKey : null,
          label: widget.labels[i],
          tooltip: widget.names[i],
          selected: widget.names[i] == widget.selected,
          onTap: () => widget.onSelect(widget.names[i]),
        );
        if (_rows(widget.widths, c.maxWidth) <= _maxRows) {
          return Wrap(
            spacing: _gap,
            runSpacing: _gap,
            children: [for (var i = 0; i < widget.names.length; i++) tab(i)],
          );
        }
        WidgetsBinding.instance.addPostFrameCallback((_) => _edges());
        final row = Listener(
          // A mouse wheel moves the row sideways.
          onPointerSignal: (e) {
            if (e is! PointerScrollEvent || !_scroll.hasClients) return;
            final pos = _scroll.position;
            final delta = e.scrollDelta.dy != 0
                ? e.scrollDelta.dy
                : e.scrollDelta.dx;
            _scroll.jumpTo(
              (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent),
            );
          },
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < widget.names.length; i++) ...[
                  if (i > 0) const SizedBox(width: _gap),
                  tab(i),
                ],
              ],
            ),
          ),
        );
        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            colors: [
              Color(_fadeStart ? 0x00000000 : 0xFF000000),
              const Color(0xFF000000),
              const Color(0xFF000000),
              Color(_fadeEnd ? 0x00000000 : 0xFF000000),
            ],
            stops: [0, 24 / rect.width, 1 - 32 / rect.width, 1],
          ).createShader(rect),
          child: row,
        );
      },
    );
  }
}

class _GroupTab extends StatelessWidget {
  const _GroupTab({
    super.key,
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onTap,
    this.picker = false,
  });

  final String label;

  /// The group's own name, shown on hover when [label] renames it.
  final String tooltip;
  final bool selected;
  final bool picker;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final text = Text(
      label,
      maxLines: picker ? 1 : null,
      overflow: picker ? TextOverflow.ellipsis : null,
      strutStyle: vpsStrut(13.5),
      style: vpsText(
        p,
        size: 13.5,
        weight: selected ? FontWeight.w600 : FontWeight.w500,
        color: selected ? p.text : p.soft,
      ),
    );
    final tab = VpsPressable(
      onTap: onTap,
      selected: picker ? null : selected,
      semanticLabel: picker ? context.appLocalizations.proxyGroup : null,
      child: AnimatedContainer(
        duration: vpsTime(context, VpsMotion.medium),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: ShapeDecoration(
          color: selected ? p.thumb : const Color(0x00000000),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(VpsRadius.small),
            side: BorderSide(
              color: selected ? p.line : const Color(0x00000000),
            ),
          ),
          shadows: selected ? p.raise : null,
        ),
        child: picker
            ? Row(
                children: [
                  Expanded(child: text),
                  const SizedBox(width: 6),
                  RotatedBox(
                    quarterTurns: 1,
                    child: VpsIconView(
                      VpsIcon.chevron,
                      size: 14,
                      color: p.soft,
                    ),
                  ),
                ],
              )
            : text,
      ),
    );
    return !picker && tooltip == label
        ? tab
        : Tooltip(message: tooltip, child: tab);
  }
}

class _ProxyCard extends ConsumerWidget {
  const _ProxyCard({
    required this.proxy,
    required this.testUrl,
    required this.selected,
    this.fastest = false,
    this.ai,
    this.bestForAi = false,
    this.onTap,
  });

  final Proxy proxy;
  final String? testUrl;
  final bool selected;
  final bool fastest;

  /// Whether Claude and ChatGPT open through this node; null until tested.
  final bool? ai;
  final bool bestForAi;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = VpsPalette.of(context);
    final delay = ref.watch(
      delayProvider(proxyName: proxy.name, testUrl: testUrl),
    );
    final profileId = ref.watch(currentProfileIdProvider);
    final fresh = ref.watch(
      vpsProfileHealthProvider.select(
        (m) => m[profileId]?.isNew(proxy.name, DateTime.now()) ?? false,
      ),
    );
    final pinned = _isPinned(proxy.name);
    final status = pinned
        ? null
        : ref.watch(
            vpsNodeStatusIndexProvider.select((index) => index[proxy.name]),
          );
    final down = status?.state == VpsNodeState.maintenance;
    final busy = status?.state == VpsNodeState.congested;
    final label = vpsGroupLabel(context, proxy.name);
    final named = pinned || (_isGroupType(proxy.type) && label != proxy.name);
    final shown = named
        ? (name: label, rate: null)
        : vpsNodeTitle(context, proxy.name);
    final rate = shown.rate;
    final using = selected && !pinned;
    final lines = _isGroupType(proxy.type)
        ? ref.watch(
            currentGroupsStateProvider.select((s) {
              final all = s.value.getGroup(proxy.name)?.all;
              return all == null || all.any((x) => _isGroupType(x.type))
                  ? null
                  : all.length;
            }),
          )
        : null;
    final protocol = lines != null
        ? tr(context, '$lines 个节点自动切换', 'Switches among $lines nodes')
        : vpsNameSaysProtocol(proxy.name, proxy.type)
        ? null
        : protocolLabel(context, proxy.type);
    final (delayText, delayColor) = switch (delay) {
      null => ('—', p.muted),
      0 => ('…', p.soft),
      < 0 => (tr(context, '超时', 'Timed out'), p.muted),
      < 200 => ('$delay ms', p.good),
      < 500 => ('$delay ms', p.warn),
      _ => ('$delay ms', p.soft),
    };
    final subtitle = _subtitle(context, p, status, protocol, rate, using);
    final tagged = down || busy || fresh || fastest || bestForAi || ai != null;
    final hasSubtitle = subtitle.toPlainText().isNotEmpty;
    return VpsCard(
      onTap: onTap,
      highlight: selected,
      selected: selected,
      radius: VpsRadius.medium,
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Opacity(
        opacity: down ? 0.55 : 1,
        child: Row(
          children: [
            _NodeTile(
              label: switch (proxy.name) {
                vpsSmartGroupName || vpsAIGroupName => null,
                _ => vpsGuessCountry(proxy.name),
              },
              selected: selected,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    shown.name,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: vpsText(p, size: 14, weight: FontWeight.w600),
                  ),
                  if (tagged || hasSubtitle) ...[
                    const SizedBox(height: 2),
                    // The fastest node can also be new and best for AI.
                    // Share a line only when the whole badge fits beside
                    // the description, keeping the delay control separate.
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (hasSubtitle)
                          Text.rich(
                            subtitle,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: vpsText(
                              p,
                              size: 12,
                              color: busy
                                  ? p.warn
                                  : proxy.name == vpsSmartGroupName || using
                                  ? p.accent
                                  : p.soft,
                            ),
                          ),
                        if (down)
                          _Tag(tr(context, '维护中', 'Maintenance'), p.muted)
                        else if (busy)
                          _Tag(tr(context, '拥挤', 'Busy'), p.warn),
                        if (fresh) _Tag(tr(context, '新', 'New'), p.accent),
                        if (fastest) _Tag(tr(context, '最快', 'Fastest'), p.good),
                        if (bestForAi)
                          _Tag(tr(context, '适合 AI', 'Best for AI'), p.accent)
                        else if (ai != null)
                          _Tag(
                            ai!
                                ? tr(context, 'AI 可用', 'AI works')
                                : tr(context, 'AI 不可用', 'No AI'),
                            ai! ? p.accent : p.muted,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            _DelayCell(
              level: switch (delay) {
                null || 0 => -1,
                < 0 => 0,
                < 200 => 3,
                < 500 => 2,
                _ => 1,
              },
              testing: delay == 0,
              text: delayText,
              color: delayColor,
              onRetest: () => ref
                  .read(proxiesActionProvider.notifier)
                  .delayTest([proxy], testUrl),
            ),
          ],
        ),
      ),
    );
  }
}

extension on _ProxyCard {
  /// Under the name: a notice, what the line does, or the protocol the name
  /// does not already say and the billing rate, after "In use" when chosen.
  TextSpan _subtitle(
    BuildContext context,
    VpsPalette p,
    VpsNodeStatus? status,
    String? protocol,
    double? rate,
    bool using,
  ) {
    if (status != null && status.note.isNotEmpty) {
      final until = status.until;
      return TextSpan(
        text:
            status.note +
            (until == null
                ? ''
                : tr(
                    context,
                    ' · 预计 ${vpsDateTimeText(context, until)} 恢复',
                    ' · back about ${vpsDateTimeText(context, until)}',
                  )),
      );
    }
    if (proxy.name == vpsSmartGroupName) {
      return TextSpan(
        text: selected
            ? tr(context, '使用中 · 自动选择', 'In use · auto')
            : tr(context, '推荐 · 自动选择', 'Picks for you'),
      );
    }
    if (proxy.name == vpsAIGroupName) {
      return TextSpan(text: tr(context, 'AI 服务固定出口', 'Steady exit for AI'));
    }
    final parts = <InlineSpan>[
      if (using) TextSpan(text: tr(context, '使用中', 'In use')),
      if (protocol != null) TextSpan(text: protocol),
      if (rate != null)
        TextSpan(
          text: vpsRateText(rate),
          style: rate >= 2 ? TextStyle(color: p.warn) : null,
        ),
    ];
    return TextSpan(
      children: [
        for (final (i, part) in parts.indexed) ...[
          if (i > 0) const TextSpan(text: ' · '),
          part,
        ],
      ],
    );
  }
}

/// The bars and delay share one target, including while a probe is running.
/// Hover replaces only the bars so the reading stays visible.
class _DelayCell extends StatefulWidget {
  const _DelayCell({
    required this.level,
    required this.testing,
    required this.text,
    required this.color,
    required this.onRetest,
  });

  final int level;
  final bool testing;
  final String text;
  final Color color;
  final VoidCallback onRetest;

  @override
  State<_DelayCell> createState() => _DelayCellState();
}

class _DelayCellState extends State<_DelayCell> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final Widget shown = widget.testing
        ? const VpsSkeleton(key: ValueKey('testing'), width: 34, height: 10)
        : FittedBox(
            key: ValueKey(widget.text),
            fit: BoxFit.scaleDown,
            child: Text(
              widget.text,
              maxLines: 1,
              softWrap: false,
              style: vpsText(
                p,
                size: 12.5,
                weight: FontWeight.w600,
                color: widget.color,
              ),
            ),
          );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: VpsPressable(
        onTap: widget.testing ? null : widget.onRetest,
        semanticLabel: tr(context, '重测这个节点', 'Test this node again'),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: SizedBox(
            width: MediaQuery.textScalerOf(context).scale(52).clamp(56.0, 70.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 4,
              children: [
                SizedBox(
                  height: 16,
                  child: Center(
                    child: _hover && !widget.testing
                        ? VpsIconView(
                            key: const ValueKey('retest'),
                            VpsIcon.refresh,
                            size: 15,
                            color: p.soft,
                          )
                        : _Bars(
                            level: widget.level,
                            color: widget.color,
                            off: p.line,
                          ),
                  ),
                ),
                AnimatedSwitcher(
                  duration: vpsTime(context, VpsMotion.medium),
                  child: shown,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.label, this.color);

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.12),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(VpsRadius.small),
        ),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          maxLines: 1,
          style: vpsText(p, size: 10.5, weight: FontWeight.w600, color: color),
        ),
      ),
    );
  }
}

/// A node's leading tile: its country's flag, or a spark for the smart and
/// AI lines that fills with the accent when chosen.
class _NodeTile extends StatelessWidget {
  const _NodeTile({required this.label, required this.selected});

  final String? label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final ink = selected ? p.accentInk : p.soft;
    final filled = selected && label == null;
    return AnimatedContainer(
      duration: vpsTime(context, VpsMotion.medium),
      curve: VpsMotion.settle,
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        gradient: filled ? p.accentGradient : null,
        color: filled ? null : p.track,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(VpsRadius.medium),
          side: BorderSide(
            color: filled
                ? const Color(0x00000000)
                : selected
                ? p.accent
                : p.line,
            width: selected ? 1.5 : 1,
          ),
        ),
      ),
      child: label == null
          ? VpsIconView(VpsIcon.sparkle, size: 17, color: ink)
          : Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                VpsFlag(label!),
                Positioned(
                  right: -8,
                  bottom: -8,
                  child: AnimatedScale(
                    scale: selected ? 1 : 0,
                    duration: vpsTime(context, VpsMotion.medium),
                    curve: VpsMotion.settle,
                    child: Container(
                      width: 17,
                      height: 17,
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(
                        gradient: p.accentGradient,
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(VpsRadius.pill),
                          side: BorderSide(color: p.card, width: 1.5),
                        ),
                      ),
                      child: VpsIconView(
                        VpsIcon.tick,
                        size: 11,
                        color: p.accentInk,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Three rising bars, [level] of them lit (-1: not measured, all faint).
class _Bars extends StatelessWidget {
  const _Bars({required this.level, required this.color, required this.off});

  final int level;
  final Color color;
  final Color off;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < 3; i++) ...[
          if (i > 0) const SizedBox(width: 2.5),
          AnimatedContainer(
            duration: vpsTime(context, Duration(milliseconds: 300 + 80 * i)),
            curve: Curves.easeOutBack,
            width: 4,
            height: 6.0 + 4 * i,
            decoration: ShapeDecoration(
              color: i < level ? color : off,
              shape: const RoundedSuperellipseBorder(
                borderRadius: BorderRadius.all(Radius.circular(VpsRadius.pill)),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
