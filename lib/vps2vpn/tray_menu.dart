import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/common/app_update.dart';
import 'package:fl_clash/common/provider_reader.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/home.dart'
    show vpsMainGroupProvider, vpsServerNow;
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:riverpod/riverpod.dart';
import 'package:rust_api/tray.dart';

/// Whole system (virtual adapter) or the system proxy: exactly one of them.
void vpsUseWholeSystem(ProviderReader read, bool whole) {
  read(
    patchClashConfigProvider.notifier,
  ).update((s) => s.copyWith.tun(enable: whole));
  read(
    networkSettingProvider.notifier,
  ).update((s) => s.copyWith(systemProxy: !whole));
}

// TrayState deliberately drops runtime selections. Only the live route matters here.
final vpsTrayLineProvider = Provider<({String? line, String server})?>((ref) {
  if (vps2vpnUpstreamUi ||
      ref.watch(appSettingProvider.select((s) => s.advancedMode)) ||
      !ref.watch(isStartProvider) ||
      ref.watch(suspendProvider)) {
    return null;
  }
  final main = ref.watch(vpsMainGroupProvider);
  if (main == null) return null;
  final groups = ref.watch(groupsProvider);
  final live = groups.getGroup(main.name);
  final server = vpsServerNow(groups, live);
  if (server == null ||
      server == 'PASS' ||
      server == 'COMPATIBLE' ||
      server == vpsSmartGroupName ||
      server == vpsAIGroupName) {
    return null;
  }
  final line = switch (live?.now) {
    vpsSmartGroupName || vpsAIGroupName => live?.now,
    _ => null,
  };
  return (line: line, server: server);
});

String _trayStatus(
  TrayState state,
  ProviderReader read, {
  bool compact = false,
}) {
  final zh = currentAppLocalizations.localeName.startsWith('zh');
  String say(String cn, String en) => zh ? cn : en;
  if (!state.isStart) return say('未连接', 'Not connected');
  if (state.suspended) return say('已暂停', 'Paused');
  final route = read(vpsTrayLineProvider);
  if (route == null) return say('线路待确认', 'Route unconfirmed');
  final scope = state.mode == Mode.global
      ? say('全局', 'Global')
      : say('主线路', 'Main route');
  switch (route.server) {
    case 'DIRECT':
      return '$scope · ${say('直连', 'Direct')}';
    case 'REJECT' || 'REJECT-DROP':
      return '$scope · ${say('流量被拦截', 'Traffic blocked')}';
  }
  final connected = say('已连接', 'Connected');
  if (compact) return connected;
  final line = switch (route.line) {
    vpsSmartGroupName => say('智能线路', 'Smart line'),
    vpsAIGroupName => say('AI 专线', 'AI line'),
    _ => null,
  };
  return [connected, ?line, route.server].join(' · ');
}

/// The tray menu in simple mode, in the app's own words: where things stand,
/// Connect or Disconnect, the two routing modes and the two ways to take
/// over. Null in advanced mode, which keeps the full menu.
List<TrayMenuItem>? vpsTrayMenu({
  required TrayState state,
  required ProviderReader read,
  required VoidCallback onShow,
  required VoidCallback onExit,
}) {
  if (vps2vpnAdvancedMode || vps2vpnUpstreamUi) return null;
  final zh = currentAppLocalizations.localeName.startsWith('zh');
  String say(String cn, String en) => zh ? cn : en;
  final download = read(updateDownloadStateProvider);
  return [
    TrayMenuAction(label: _trayStatus(state, read), enabled: false),
    const TrayMenuSeparator(),
    TrayMenuAction(
      label: state.isStart ? say('断开', 'Disconnect') : say('连接', 'Connect'),
      onSelected: () => read(commonActionProvider.notifier).toggleRunning(),
    ),
    if (state.isStart)
      TrayMenuAction(
        label: say('断开所有连接', 'Close all connections'),
        onSelected: () => read(coreActionProvider.notifier).closeConnections(),
      ),
    const TrayMenuSeparator(),
    TrayMenuCheckbox(
      label: say('规则模式', 'Rule mode'),
      checked: state.mode != Mode.global,
      onSelected: () =>
          read(setupActionProvider.notifier).changeMode(Mode.rule),
    ),
    TrayMenuCheckbox(
      label: say('全局模式', 'Global mode'),
      checked: state.mode == Mode.global,
      onSelected: () =>
          read(setupActionProvider.notifier).changeMode(Mode.global),
    ),
    const TrayMenuSeparator(),
    TrayMenuCheckbox(
      label: say('系统代理', 'System proxy'),
      checked: !state.tunEnable,
      onSelected: () => vpsUseWholeSystem(read, false),
    ),
    TrayMenuCheckbox(
      label: say('虚拟网卡', 'TUN'),
      checked: state.tunEnable,
      onSelected: () => vpsUseWholeSystem(read, true),
    ),
    const TrayMenuSeparator(),
    if (download is UpdateReady) ...[
      TrayMenuAction(
        label: say(
          '安装更新 ${download.tag.replaceFirst('v', '')}',
          'Install update ${download.tag.replaceFirst('v', '')}',
        ),
        onSelected: () => read(commonActionProvider.notifier).installUpdate(),
      ),
      const TrayMenuSeparator(),
    ],
    TrayMenuAction(
      label: say('打开 vps2vpn', 'Open vps2vpn'),
      onSelected: onShow,
    ),
    TrayMenuAction(label: say('退出', 'Quit'), onSelected: onExit),
  ];
}

/// The tray's hover text: the app's name and whether it is connected.
String vpsTrayTip(TrayState state, String appName, ProviderReader read) {
  if (vps2vpnAdvancedMode || vps2vpnUpstreamUi) return appName;
  return '$appName · ${_trayStatus(state, read, compact: true)}';
}
