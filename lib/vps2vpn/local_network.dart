// vps2vpn: a silent line may be this computer's own network, or a login page.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/diagnose.dart' show vpsReachesInternet;
import 'package:fl_clash/vps2vpn/probe_process.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum VpsLocalNet { online, offline, portal, unknown }

final vpsPortalPage = Uri.parse('http://www.msftconnecttest.com/redirect');

typedef VpsNic = ({String name, List<InternetAddress> addresses});

bool vpsHasOwnAddress(List<VpsNic> cards, {String tun = appName}) => cards.any(
  (card) =>
      card.name != tun &&
      card.addresses.any((a) => !a.isLoopback && !a.isLinkLocal),
);

Future<List<VpsNic>> _cards() async => [
  for (final card in await NetworkInterface.list())
    (name: card.name, addresses: card.addresses),
];

/// Under TUN, LocalAccess may be our own adapter swallowing Windows' probe.
VpsLocalNet vpsReadConnectivity(
  String lines, {
  required bool viaTun,
  String tun = appName,
}) {
  final levels = <String>{};
  for (final line in const LineSplitter().convert(lines)) {
    if (line.trim().isEmpty) continue;
    final at = line.lastIndexOf('|');
    if (at <= 0) return VpsLocalNet.unknown;
    final level = line.substring(at + 1).trim();
    if (!const {
      'None',
      'LocalAccess',
      'ConstrainedInternetAccess',
      'InternetAccess',
    }.contains(level)) {
      return VpsLocalNet.unknown;
    }
    if (line.substring(0, at) != tun) levels.add(level);
  }
  if (levels.contains('InternetAccess')) return VpsLocalNet.online;
  if (levels.contains('ConstrainedInternetAccess')) return VpsLocalNet.portal;
  if (levels.contains('LocalAccess')) {
    return viaTun ? VpsLocalNet.unknown : VpsLocalNet.offline;
  }
  return levels.isEmpty ? VpsLocalNet.unknown : VpsLocalNet.offline;
}

const _connectivityScript =
    r"$ErrorActionPreference = 'Stop'; "
    r'[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); '
    r'$n = @{}; Get-NetAdapter | ForEach-Object { '
    r"$n[$_.InterfaceGuid.Trim('{}').ToLower()] = $_.Name }; "
    r'$null = [Windows.Networking.Connectivity.NetworkInformation, '
    r'Windows.Networking.Connectivity, ContentType = WindowsRuntime]; '
    r'foreach ($p in [Windows.Networking.Connectivity.NetworkInformation]'
    r'::GetConnectionProfiles()) { $a = $p.NetworkAdapter; if ($a) { '
    r'$k = "$($a.NetworkAdapterId)".ToLower(); if ($n.ContainsKey($k)) { '
    r'"$($n[$k])|$($p.GetNetworkConnectivityLevel())" } } }';

final _windowsProbe = VpsProcessProbe();

Future<String> _windowsConnectivity(VpsProbeCancellation? cancellation) async {
  final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  final utf16 = [
    for (final unit in _connectivityScript.codeUnits) ...[
      unit & 0xff,
      unit >> 8,
    ],
  ];
  return _windowsProbe.run(
    '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe',
    ['-NoProfile', '-NonInteractive', '-EncodedCommand', base64Encode(utf16)],
    cancellation: cancellation,
  );
}

Future<VpsLocalNet> vpsCheckLocalNetwork({
  required bool viaTun,
  Future<List<VpsNic>> Function()? cards,
  Future<String> Function()? connectivity,
  Future<bool> Function()? reaches,
  VpsProbeCancellation? cancellation,
}) async {
  if (cancellation?.cancelled == true) return VpsLocalNet.unknown;
  try {
    final list = await (cards ?? _cards)();
    if (cancellation?.cancelled == true) return VpsLocalNet.unknown;
    if (!vpsHasOwnAddress(list)) return VpsLocalNet.offline;
  } catch (_) {}
  if (cancellation?.cancelled == true) return VpsLocalNet.unknown;
  final ask =
      connectivity ??
      (Platform.isWindows ? () => _windowsConnectivity(cancellation) : null);
  if (ask == null) return VpsLocalNet.unknown;
  final VpsLocalNet verdict;
  try {
    final text = await ask();
    if (cancellation?.cancelled == true) return VpsLocalNet.unknown;
    verdict = vpsReadConnectivity(text, viaTun: viaTun);
  } catch (_) {
    return VpsLocalNet.unknown;
  }
  // Without TUN our sockets go straight out, so they can overrule Windows.
  if (verdict == VpsLocalNet.offline &&
      !viaTun &&
      await (reaches ?? vpsReachesInternet)()) {
    return VpsLocalNet.unknown;
  }
  return cancellation?.cancelled == true ? VpsLocalNet.unknown : verdict;
}

final vpsLocalNetProvider = FutureProvider.autoDispose<VpsLocalNet>((
  ref,
) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return VpsLocalNet.unknown;
  }
  final cancellation = VpsProbeCancellation();
  ref.onDispose(cancellation.cancel);
  final viaTun = ref.watch(
    patchClashConfigProvider.select((s) => s.tun.enable),
  );
  final verdict = await vpsCheckLocalNetwork(
    viaTun: viaTun,
    cancellation: cancellation,
  );
  if (!ref.mounted) return VpsLocalNet.unknown;
  // Watched only while the line is down: offline and portal look again
  // soon; online and unknown too, more slowly, as the network may change
  // under a line that stays down (#315).
  final again = Timer(
    verdict == VpsLocalNet.offline || verdict == VpsLocalNet.portal
        ? const Duration(seconds: 15)
        : const Duration(minutes: 1),
    ref.invalidateSelf,
  );
  ref.onDispose(again.cancel);
  return verdict;
});
