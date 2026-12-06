// vps2vpn: a dead line may only have moved address; fetch the subscription
// once, quietly, before calling it dead.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/account.dart' show vpsDateTimeText;
import 'package:fl_clash/vps2vpn/home.dart' show vpsMainGroupProvider;
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/kit.dart' show tr;
import 'package:fl_clash/vps2vpn/node_status.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/profile_health.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _freshEnough = Duration(minutes: 10);
const _between = Duration(minutes: 30);

final _triedAt = <int, DateTime>{};

bool vpsShouldRefresh({
  required DateTime now,
  required DateTime? updatedAt,
  required DateTime? triedAt,
}) =>
    isDueSince(updatedAt, _freshEnough, now: now) &&
    (triedAt == null || now.difference(triedAt) >= _between);

final vpsStaleRefreshProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  if (!ref.watch(isStartProvider) || ref.watch(suspendProvider)) return;
  final profile = ref.watch(currentProfileProvider);
  if (profile == null || profile.type != ProfileType.url) return;
  final group = ref.watch(vpsMainGroupProvider);
  if (group == null) return;
  final delay = ref.watch(
    delayProvider(proxyName: group.name, testUrl: group.testUrl),
  );
  if (delay == null || delay >= 0) return;
  final now = DateTime.now();
  if (!vpsShouldRefresh(
    now: now,
    updatedAt: profile.lastUpdateDate,
    triedAt: _triedAt[profile.id],
  )) {
    return;
  }
  _triedAt[profile.id] = now;
  final action = ref.read(profilesActionProvider.notifier);
  final health = ref.read(vpsProfileHealthProvider.notifier);
  final before = health.of(profile.id);
  unawaited(() async {
    try {
      await action.updateProfile(profile);
    } catch (_) {
      return;
    }
    if (!ref.mounted) return;
    final current = ref.read(currentProfileProvider);
    if (current?.id != profile.id || current?.url != profile.url) return;
    final h = health.of(profile.id);
    if (h == null ||
        identical(h, before) ||
        !h.ok ||
        !h.changeKnown ||
        !h.changed) {
      return;
    }
    final context = globalState.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    dialogs.showBanner(
      tr(
        context,
        '线路没有响应；订阅内容已更新，请重试连接',
        'The line stopped answering. The subscription content was updated; retry the connection.',
      ),
    );
  }());
});

/// A top-up or renewal since: the header and its Announce line are stale.
bool vpsHeaderBehindPanel(SubscriptionInfo sub, VpsMember m) {
  final total = m.unlimited ? 0 : math.max(1, (m.quotaGb * (1 << 30)).floor());
  final expire = (m.expireAt?.millisecondsSinceEpoch ?? 0) ~/ 1000;
  return (sub.total - total).abs() > (1 << 20) ||
      (sub.expire - expire).abs() > 60;
}

final _syncedAt = <int, DateTime>{};

final vpsPanelSyncProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  final member = ref.watch(vpsMemberNowProvider).value?.member;
  final profile = ref.watch(currentProfileProvider);
  final sub = profile?.subscriptionInfo;
  if (member == null ||
      profile == null ||
      sub == null ||
      profile.type != ProfileType.url ||
      !vpsHeaderBehindPanel(sub, member)) {
    return;
  }
  final now = DateTime.now();
  final last = _syncedAt[profile.id];
  if (last != null && now.difference(last) < const Duration(hours: 1)) return;
  _syncedAt[profile.id] = now;
  unawaited(
    ref
        .read(profilesActionProvider.notifier)
        .updateProfile(profile)
        .catchError((Object _) {}),
  );
});

/// Fetches the subscription when the panel's [version] is not the one the
/// last fetch went with, and remembers it only once a fetch of the same
/// subscription was actually committed: not when it was deleted or its
/// source changed meanwhile ([update] returns false, or [stillSame] does).
Future<bool> vpsFollowConfigVersion({
  required String version,
  required Future<String?> Function() load,
  required Future<void> Function(String) save,
  required Future<bool> Function() update,
  bool Function() stillSame = _always,
}) async {
  if (await load() == version) return false;
  if (!await update() || !stillSame()) return false;
  await save(version);
  return true;
}

bool _always() => true;

/// After a failed or skipped try, the next one waits this long; it doubles
/// up to half an hour, so a broken subscription is not fetched every minute.
@visibleForTesting
Duration vpsConfigRetryDelay(int failures) {
  final minutes = 1 << failures.clamp(0, 5);
  return Duration(minutes: minutes < 30 ? minutes : 30);
}

final _configBusy = <int>{};
final _configTriedAt = <int, DateTime>{};
final _configFailures = <int, int>{};
final _configDone = <int, String>{}; // acknowledged, as last read
final _configWanted = <int, String>{}; // the newest version announced

final vpsConfigVersionSyncProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  final version = ref.watch(
    vpsMemberNowProvider.select((s) => s.value?.member?.configVersion),
  );
  final profile = ref.watch(currentProfileProvider);
  if (version == null || profile == null || profile.type != ProfileType.url) {
    return;
  }
  _configWanted[profile.id] = version;
  if (_configDone[profile.id] == version) return;
  Timer? again;
  ref.onDispose(() => again?.cancel());
  // A try too recent: look again once the back-off is over, so a version
  // announced meanwhile is not lost until something else changes.
  void retryIn(Duration delay) {
    again?.cancel();
    again = Timer(delay, () {
      if (ref.mounted) ref.invalidateSelf();
    });
  }

  // A try still running looks again when it ends (see whenComplete below).
  if (_configBusy.contains(profile.id)) return;
  final now = DateTime.now();
  final tried = _configTriedAt[profile.id];
  final wait = vpsConfigRetryDelay(_configFailures[profile.id] ?? 0);
  if (tried != null && now.difference(tried) < wait) {
    retryIn(wait - now.difference(tried));
    return;
  }
  _configBusy.add(profile.id);
  final action = ref.read(profilesActionProvider.notifier);
  final url = profile.url;
  unawaited(
    vpsFollowConfigVersion(
          version: version,
          load: () => preferences.getVpsConfigVersion(profile.id),
          save: (v) => preferences.setVpsConfigVersion(profile.id, v),
          update: () {
            _configTriedAt[profile.id] = DateTime.now();
            return action.updateProfileApplied(profile);
          },
          stillSame: () =>
              ref.mounted &&
              ref.read(profilesProvider).getProfile(profile.id)?.url == url,
        )
        .then((_) async {
          final stored = await preferences.getVpsConfigVersion(profile.id);
          if (stored != null) _configDone[profile.id] = stored;
          if (stored == version) {
            _configFailures.remove(profile.id);
          } else {
            _configFailures[profile.id] =
                (_configFailures[profile.id] ?? 0) + 1;
          }
        })
        .catchError((Object _) {
          _configFailures[profile.id] = (_configFailures[profile.id] ?? 0) + 1;
        })
        .whenComplete(() {
          _configBusy.remove(profile.id);
          // Not acknowledged, or a newer one came meanwhile: go again (the
          // back-off above spaces the tries).
          if (ref.mounted &&
              _configDone[profile.id] != _configWanted[profile.id]) {
            ref.invalidateSelf();
          }
        }),
  );
});

final _toldDownProvider = Provider<Set<(String, DateTime?)>>((ref) {
  ref.watch(vpsNodeStatusOwnerProvider);
  return {};
});

/// The panel's word on its servers reaches the Core, and the smart line is
/// rebuilt around a server going into or out of maintenance.
final vpsNodeStatusSyncProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  vpsSynchronizeNodeStatus(ref);
});

void vpsSynchronizeNodeStatus(Ref ref) {
  final owner = ref.watch(vpsNodeStatusOwnerProvider);
  final told = ref.watch(_toldDownProvider);
  final result = ref.watch(vpsMemberNowProvider);
  if (result.isLoading || result.hasError) return;
  final member = result.value?.member;
  if (member == null) return;
  final nodes = member.nodes ?? const <VpsNodeStatus>[];
  Timer? ends;
  ref.onDispose(() => ends?.cancel());
  void apply() {
    if (!ref.mounted ||
        !identical(owner, ref.read(vpsNodeStatusOwnerProvider))) {
      return;
    }
    final now = DateTime.now();
    final changed = ref
        .read(vpsNodeStatusProvider.notifier)
        .set(nodes, owner: owner, now: now);
    ends?.cancel();
    final next = vpsNodeStatusNextEnd(nodes, now);
    if (next != null) {
      ends = Timer(next.difference(now) + const Duration(seconds: 1), apply);
    }
    if (!changed) return;
    if (!ref.read(isStartProvider)) return;
    ref.read(setupActionProvider.notifier).applyProfileDebounce(force: true);
    final group = ref.read(vpsMainGroupProvider);
    final picked = group == null
        ? null
        : ref.read(selectedProxyNameProvider(group.name));
    final down = ref.read(vpsNodeStatusIndexProvider)[picked];
    if (picked == null ||
        picked == vpsSmartGroupName ||
        down?.state != VpsNodeState.maintenance ||
        !told.add((picked, down!.until))) {
      return;
    }
    final context = globalState.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    dialogs.showBanner(vpsMaintenanceText(context, picked, down));
  }

  scheduleMicrotask(apply);
}

String vpsMaintenanceText(
  BuildContext context,
  String name,
  VpsNodeStatus status,
) {
  final until = status.until;
  final back = until == null ? '' : vpsDateTimeText(context, until);
  final note = status.note.isEmpty ? '' : '：${status.note}';
  return tr(
    context,
    '$name 在维护$note${back.isEmpty ? '' : '（预计 $back 恢复）'}。照样可以连接；无法连接时到「节点」换一个节点或改用智能线路。',
    '$name is down for maintenance'
        '${status.note.isEmpty ? '' : ': ${status.note}'}'
        '${back.isEmpty ? '' : ' (back about $back)'}. You can still use it; '
        'if it does not answer, pick another in Nodes or use the smart line.',
  );
}
