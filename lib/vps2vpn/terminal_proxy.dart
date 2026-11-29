import 'dart:io';

import 'package:fl_clash/vps2vpn/probe_process.dart';
import 'package:fl_clash/vps2vpn/takeover.dart' show vpsSystemTool;
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _proxyKeys = ['https_proxy', 'HTTPS_PROXY', 'http_proxy', 'HTTP_PROXY'];
const _observedKeys = [
  ..._proxyKeys,
  'all_proxy',
  'ALL_PROXY',
  'no_proxy',
  'NO_PROXY',
];

enum VpsProxyEvidenceKind { absent, localAddress, otherAddress, uncertain }

class VpsProxyEnvironment {
  VpsProxyEnvironment(Map<String, String> values)
    : _values = Map.unmodifiable({
        for (final key in _observedKeys)
          if (values[key]?.trim() case final String value when value.isNotEmpty)
            key: value,
      });

  final Map<String, String> _values;

  String? get selected =>
      _proxyKeys.map((key) => _values[key]).nonNulls.firstOrNull;
  bool get hasBypass =>
      _values.containsKey('no_proxy') || _values.containsKey('NO_PROXY');
  bool get conflict =>
      _values.entries
          .where((entry) => !entry.key.toLowerCase().startsWith('no_'))
          .map((entry) => entry.value)
          .toSet()
          .length >
      1;

  VpsProxyEvidenceKind assess(int port) {
    if (_values.isEmpty) return VpsProxyEvidenceKind.absent;
    if (conflict || hasBypass) return VpsProxyEvidenceKind.uncertain;
    final value = selected;
    if (value == null) return VpsProxyEvidenceKind.uncertain;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'http' ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasQuery ||
        uri.hasFragment) {
      return VpsProxyEvidenceKind.uncertain;
    }
    return uri.port == port &&
            const [
              '127.0.0.1',
              'localhost',
              '::1',
            ].contains(uri.host.toLowerCase())
        ? VpsProxyEvidenceKind.localAddress
        : VpsProxyEvidenceKind.otherAddress;
  }
}

Map<String, String> vpsProxyRegistryValues(String output) {
  final values = <String, String>{};
  for (final match in RegExp(
    r'^\s*((?:https?|all|no)_proxy)\s+REG_(?:SZ|EXPAND_SZ)\s+(.*)$',
    caseSensitive: false,
    multiLine: true,
  ).allMatches(output)) {
    values[match[1]!.toUpperCase()] = match[2]!.trim();
  }
  return values;
}

class VpsTerminalProxyEvidence {
  const VpsTerminalProxyEvidence({
    required this.appEnvironment,
    required this.registryAttempted,
    this.userDefaults,
  });

  final VpsProxyEnvironment appEnvironment;
  final bool registryAttempted;
  final VpsProxyEnvironment? userDefaults;
}

typedef VpsRegistryProxyReader = Future<String> Function(VpsProbeCancellation);

final _registryProbe = VpsProcessProbe();

final vpsRegistryProxyReaderProvider = Provider<VpsRegistryProxyReader?>((ref) {
  if (!Platform.isWindows) return null;
  return (cancel) => _registryProbe.run(vpsSystemTool('reg'), [
    'query',
    r'HKCU\Environment',
  ], cancellation: cancel);
});

final vpsProcessEnvironmentProvider = Provider<Map<String, String>>(
  (ref) => Platform.environment,
);

final vpsTerminalProxyEvidenceProvider = FutureProvider.autoDispose((
  ref,
) async {
  final cancellation = VpsProbeCancellation();
  ref.onDispose(cancellation.cancel);
  final app = VpsProxyEnvironment(ref.watch(vpsProcessEnvironmentProvider));
  final read = ref.watch(vpsRegistryProxyReaderProvider);
  VpsProxyEnvironment? user;
  if (read != null) {
    try {
      user = VpsProxyEnvironment(
        vpsProxyRegistryValues(await read(cancellation)),
      );
    } catch (_) {}
  }
  return VpsTerminalProxyEvidence(
    appEnvironment: app,
    registryAttempted: read != null,
    userDefaults: user,
  );
});
