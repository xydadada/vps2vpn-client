import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/plugins/wifi_ssid.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/on_demand.dart';
import 'package:flutter/widgets.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rust_api/rust_api.dart' show NetworkState, networkChanges;

typedef SsidReader = Future<String?> Function();

class ConnectivityManager extends ConsumerStatefulWidget {
  final Function(NetworkState state)? onConnectivityChanged;
  final Stream<NetworkState>? connectivityStream;
  final SsidReader? readSsid;
  final Widget child;

  const ConnectivityManager({
    super.key,
    this.onConnectivityChanged,
    this.connectivityStream,
    this.readSsid,
    required this.child,
  });

  @override
  ConsumerState<ConnectivityManager> createState() =>
      _ConnectivityManagerState();
}

class _ConnectivityManagerState extends ConsumerState<ConnectivityManager> {
  late final StreamSubscription subscription;
  late final SsidReader _readSsid = widget.readSsid ?? wifiSsidManager.getSsid;

  int _ssidRequestId = 0;
  bool _onWifi = false;
  // One platform read at a time: a wedged one (wifid, nmcli, WLAN API) is
  // waited on, not joined by a new blocking worker per network event (#317).
  // A newer event reads again once the one in flight ends.
  Future<String?>? _reading;
  static const _ssidDeadline = Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    final stream =
        widget.connectivityStream ??
        (system.isAndroid ? app!.networkChanges : networkChanges());
    subscription = stream.listen(_handleResults);
    ref.listenManual(excludeSSIDsProvider.select((state) => state.isNotEmpty), (
      previous,
      next,
    ) {
      if (previous != next) {
        unawaited(_updateSsid());
      }
    });
    ref.listenManual(
      locationPermissionsProvider.select(
        (permission) => permission == WifiSsidPermission.granted,
      ),
      (previous, next) {
        if (previous != next) {
          unawaited(_updateSsid());
        }
      },
    );
  }

  void _handleResults(NetworkState state) {
    _onWifi = state.wifi;
    unawaited(_updateSsid());
    widget.onConnectivityChanged?.call(state);
  }

  Future<void> _updateSsid() async {
    final requestId = ++_ssidRequestId;
    // The SSID costs a blocking platform call and a location permission on
    // Android, macOS and Windows, and nothing reads it until a network is
    // excluded.
    if (!_onWifi ||
        ref.read(safeModeProvider) ||
        ref.read(excludeSSIDsProvider).isEmpty) {
      _publishSsid(requestId, null);
      return;
    }
    try {
      final pending = _reading;
      if (pending != null) {
        try {
          await pending.timeout(_ssidDeadline);
        } catch (_) {}
        if (requestId != _ssidRequestId) return;
        if (identical(_reading, pending)) {
          throw TimeoutException('Wi-Fi name read still running');
        }
      }
      final read = _readSsid();
      _reading = read;
      unawaited(
        read.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
          if (identical(_reading, read)) _reading = null;
        }),
      );
      final ssid = await read.timeout(_ssidDeadline);
      if (_publishSsid(requestId, ssid)) {
        commonPrint.log(
          ssid == null ? 'Wi-Fi name unavailable' : 'Wi-Fi name available',
          logLevel: LogLevel.info,
        );
      }
    } catch (error) {
      commonPrint.log(
        'Unable to read the Wi-Fi name (${diagnosticError(error)})',
        logLevel: LogLevel.warning,
      );
      _publishSsid(requestId, null);
    }
  }

  bool _publishSsid(int requestId, String? ssid) {
    if (requestId != _ssidRequestId || !mounted) {
      return false;
    }
    ref.read(currentSSIDProvider.notifier).value = ssid;
    return true;
  }

  @override
  void dispose() {
    subscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
