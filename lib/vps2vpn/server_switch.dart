// The smart line moving to another server changes the exit IP: say so instead
// of changing it silently (R-13, server HISTORY.md). A hand pick says nothing.

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/home.dart'
    show vpsMainGroupProvider, vpsNodeLabel;
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/notice.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The server the smart line is on: what the fallback nearest the line
/// picked (core/vps2vpn_smart.go). Null when the smart line has one server.
String? vpsSmartServer(List<Group> groups) {
  var group = groups.getGroup(vpsSmartGroupName);
  if (group?.type != GroupType.Fallback) return null;
  String? server;
  final seen = <String>{};
  while (group != null) {
    final now = group.now;
    if (!seen.add(group.name) || now == null || now.isEmpty) return null;
    if (group.type == GroupType.Fallback) server = now;
    group = groups.getGroup(now);
  }
  return server;
}

@immutable
class VpsServerSwitch {
  const VpsServerSwitch(this.from, this.to);

  final String from;
  final String to;

  @override
  bool operator ==(Object other) =>
      other is VpsServerSwitch && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

/// [inUse] null is "not known now" (groups reloading, the app paused), which
/// keeps what was seen; false forgets it.
typedef VpsSmartServerSeen = ({Object? scope, bool? inUse, String? server});

class VpsServerWatch {
  Object? _scope;
  String? _last;

  VpsServerSwitch? see(VpsSmartServerSeen now) {
    if (now.scope != _scope || now.inUse == false) {
      _scope = now.scope;
      _last = now.inUse == true ? now.server : null;
      return null;
    }
    final server = now.server;
    if (now.inUse == null || server == null) return null;
    final from = _last;
    _last = server;
    return from != null && from != server
        ? VpsServerSwitch(from, server)
        : null;
  }
}

final vpsSmartServerSeenProvider = Provider<VpsSmartServerSeen>((ref) {
  final scope = ref.watch(currentProfileProvider.select((p) => p?.id));
  if (!ref.watch(isStartProvider)) {
    return (scope: scope, inUse: false, server: null);
  }
  final group = ref.watch(vpsMainGroupProvider);
  final groups = ref.watch(groupsProvider);
  final now = group == null ? null : groups.getGroup(group.name)?.now;
  if (ref.watch(suspendProvider) || now == null || now.isEmpty) {
    return (scope: scope, inUse: null, server: null);
  }
  final inUse = now == vpsSmartGroupName;
  return (
    scope: scope,
    inUse: inUse,
    server: inUse ? vpsSmartServer(groups) : null,
  );
});

class VpsServerSwitches extends Notifier<VpsServerSwitch?> {
  final _watch = VpsServerWatch();

  @override
  VpsServerSwitch? build() {
    _watch.see(ref.read(vpsSmartServerSeenProvider));
    ref.listen(vpsSmartServerSeenProvider, (was, now) {
      final moved = _watch.see(now);
      if (moved != null) {
        state = moved;
      } else if (now.inUse == false || now.scope != was?.scope) {
        state = null;
      }
    });
    return null;
  }

  void dismiss() => state = null;
}

final vpsServerSwitchProvider =
    NotifierProvider<VpsServerSwitches, VpsServerSwitch?>(
      VpsServerSwitches.new,
    );

const _lightningPrefix = '⚡ ';

String _serverLabel(BuildContext context, String name) => vpsNodeLabel(
  context,
  name.startsWith(_lightningPrefix)
      ? name.substring(_lightningPrefix.length)
      : name,
);

class VpsServerSwitchNotice extends ConsumerWidget {
  const VpsServerSwitchNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moved = ref.watch(vpsServerSwitchProvider);
    if (moved == null) return const SizedBox.shrink();
    final from = _serverLabel(context, moved.from);
    final to = _serverLabel(context, moved.to);
    return VpsNotice(
      color: VpsPalette.of(context).warn,
      lines: [
        tr(
          context,
          '智能线路已从「$from」换到「$to」，出口 IP 变了',
          'The smart line moved from "$from" to "$to"; your exit IP changed',
        ),
        tr(
          context,
          '网站看到的 IP 也跟着变了，个别网站可能需要重新登录。',
          'Sites now see a different IP; some may ask you to sign in again.',
        ),
      ],
      onDismiss: ref.read(vpsServerSwitchProvider.notifier).dismiss,
    );
  }
}
