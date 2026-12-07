import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';

List<Group> computeSort({
  required List<Group> groups,
  required ProxiesSortType sortType,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  if (sortType == ProxiesSortType.none || groups.isEmpty) {
    return groups;
  }
  if (sortType == ProxiesSortType.name) {
    return [
      for (final group in groups)
        group.copyWith(
          all: List.of(group.all)..sort((a, b) => a.name.compareTo(b.name)),
        ),
    ];
  }

  final groupsByName = {for (final group in groups) group.name: group};
  final realStates = <String, SelectedProxyState>{};
  final maxHops = groupsByName.length;

  SelectedProxyState resolveGroupState(String groupName) {
    final cached = realStates[groupName];
    if (cached != null) return cached;
    var currentName = groupName;
    String? resolvedTestUrl;
    var hops = 0;
    while (hops++ <= maxHops) {
      final group = groupsByName[currentName];
      if (group == null) {
        break;
      }
      final nextName = group.getCurrentSelectedName(
        selectedMap[currentName] ?? '',
      );
      if (nextName.isEmpty) {
        break;
      }
      resolvedTestUrl = group.testUrl;
      currentName = nextName;
    }
    return realStates[groupName] = SelectedProxyState(
      proxyName: currentName,
      testUrl: resolvedTestUrl,
      group: true,
    );
  }

  int priorityOf(int delay) {
    if (delay > 0) return 0;
    if (delay == 0) return 1;
    if (delay == delayTimedOutValue) return 2;
    return 3;
  }

  return [
    for (final group in groups)
      () {
        final proxies = group.all;
        if (proxies.length <= 1) {
          return group;
        }
        final testUrl = group.testUrl.takeFirstValid([defaultTestUrl]);
        final fallbackDelays = delayMap[testUrl];
        final entries =
            List<({Proxy proxy, int priority, int delay, bool group})>.generate(
              proxies.length,
              (index) {
                final proxy = proxies[index];
                final name = proxy.name;
                final int delay;
                final bool isGroup;
                if (name.isEmpty) {
                  delay = fallbackDelays?[name] ?? 0;
                  isGroup = false;
                } else if (!groupsByName.containsKey(name)) {
                  delay = fallbackDelays?[name] ?? 0;
                  isGroup = true;
                } else {
                  final state = resolveGroupState(name);
                  final stateTestUrl = state.testUrl?.trim();
                  final currentDelayMap =
                      stateTestUrl != null && stateTestUrl.isNotEmpty
                      ? delayMap[stateTestUrl]
                      : fallbackDelays;
                  delay = currentDelayMap?[state.proxyName] ?? 0;
                  isGroup = state.group;
                }
                return (
                  proxy: proxy,
                  priority: priorityOf(delay),
                  delay: delay,
                  group: isGroup,
                );
              },
              growable: false,
            )..sort((a, b) {
              if (a.priority != b.priority) {
                return a.priority.compareTo(b.priority);
              }
              if (a.delay != b.delay) {
                return a.delay.compareTo(b.delay);
              }
              if (a.group && !b.group) return -1;
              if (!a.group && b.group) return 1;
              return 0;
            });
        return group.copyWith(
          all: List<Proxy>.generate(
            entries.length,
            (index) => entries[index].proxy,
            growable: false,
          ),
        );
      }(),
  ];
}

/// Built-in adapters whose delay probe always fails, so a timeout says nothing.
const _unprobeableProxyTypes = {
  'Reject',
  'RejectDrop',
  'Pass',
  'PassRule',
  'Rematch',
  'Compatible',
  'Dns',
};

List<Group> computeHideTimeout({
  required List<Group> groups,
  required List<Group> allGroups,
  required DelayMap delayMap,
  required Map<String, String> selectedMap,
  required String defaultTestUrl,
}) {
  if (groups.isEmpty || delayMap.isEmpty) {
    return groups;
  }
  final allGroupsByName = {for (final group in allGroups) group.name: group};
  return [
    for (final group in groups)
      () {
        final groupTestUrl = group.testUrl.takeFirstValid([defaultTestUrl]);
        final groupDelays = delayMap[groupTestUrl];
        if (groupDelays == null || groupDelays.isEmpty) {
          return group;
        }
        final groupWithNow = allGroupsByName[group.name] ?? group;
        final selectedName = groupWithNow.getCurrentSelectedName(
          selectedMap[group.name] ?? '',
        );
        final all = group.all;
        final visible = <Proxy>[];
        for (final proxy in all) {
          // A group's delay is its pick's, and hiding it would take away the
          // only way to choose the group where the mode does not show it alone.
          if (proxy.name == selectedName ||
              allGroupsByName.containsKey(proxy.name) ||
              _unprobeableProxyTypes.contains(proxy.type)) {
            visible.add(proxy);
            continue;
          }
          final delay = groupDelays[proxy.name];
          if (delay == null || delay > 0) {
            visible.add(proxy);
          }
        }
        if (visible.isEmpty || visible.length == all.length) {
          return group;
        }
        return group.copyWith(all: visible);
      }(),
  ];
}

SelectedProxyState getRealSelectedProxyState(
  SelectedProxyState state, {
  required List<Group> groups,
  required Map<String, String> selectedMap,
}) {
  if (state.proxyName.isEmpty) return state;
  final group = groups.getGroup(state.proxyName);
  final newState = state.copyWith(group: true);
  if (group == null) return newState;
  final currentSelectedName = group.getCurrentSelectedName(
    selectedMap[newState.proxyName] ?? '',
  );
  if (currentSelectedName.isEmpty) {
    return newState;
  }
  return getRealSelectedProxyState(
    newState.copyWith(proxyName: currentSelectedName, testUrl: group.testUrl),
    groups: groups,
    selectedMap: selectedMap,
  );
}

SelectedProxyState computeRealSelectedProxyState(
  String proxyName, {
  required List<Group> groups,
  required Map<String, String> selectedMap,
}) {
  return getRealSelectedProxyState(
    SelectedProxyState(proxyName: proxyName),
    groups: groups,
    selectedMap: selectedMap,
  );
}

String delayTestKey(String testUrl, String proxyName) {
  return '$testUrl\u0000$proxyName';
}

DelayState computeProxyDelayState({
  required String proxyName,
  required String testUrl,
  required List<Group> groups,
  required Map<String, String> selectedMap,
  required DelayMap delayMap,
}) {
  final state = computeRealSelectedProxyState(
    proxyName,
    groups: groups,
    selectedMap: selectedMap,
  );
  final currentDelayMap =
      delayMap[state.testUrl.takeFirstValid([testUrl])] ?? {};
  final delay = currentDelayMap[state.proxyName];
  return DelayState(delay: delay ?? 0, group: state.group);
}
