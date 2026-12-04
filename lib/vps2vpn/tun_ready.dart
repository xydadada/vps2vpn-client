// vps2vpn: the adapter is up a moment before its routes and DNS carry a page.

import 'dart:async';
import 'dart:io';

import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the home screen may say about TUN once the line itself answers.
enum VpsTunReadiness {
  /// Pages load (or TUN is not in use, so there is nothing to wait for).
  ready,

  /// Every try within the budget failed or got the wrong answer.
  notThrough,

  /// Nothing usable to try: no valid http(s) test URL.
  unknown,
}

const _patience = Duration(seconds: 15);
const _try = Duration(seconds: 3);
const _pause = Duration(milliseconds: 750);

/// Later checks after a failed start, until one gets through. One short
/// try each, never a tight loop.
const vpsTunRecheck = [
  Duration(seconds: 20),
  Duration(seconds: 40),
  Duration(seconds: 80),
  Duration(seconds: 160),
  Duration(minutes: 5),
];

/// Whether [status] is the answer [url] is meant to give. Redirects are not
/// followed, so a captive portal's 302 is a failure; a `generate_204` style
/// URL must answer exactly 204, since portals answer those with a 200 page.
bool vpsTunAnswerOk(Uri url, int status) {
  if (url.path.endsWith('_204') || url.path.endsWith('/204')) {
    return status == 204;
  }
  return status >= 200 && status < 300;
}

Uri? vpsTunProbeUrl(String raw) {
  final url = Uri.tryParse(raw.trim());
  if (url == null || !url.hasAuthority || url.host.isEmpty) return null;
  if (url.scheme != 'http' && url.scheme != 'https') return null;
  return url;
}

/// One GET to [url] that must finish within [limit]; returns its status.
typedef VpsTunGet = Future<int> Function(Uri url, Duration limit);

/// Tries [url] until it answers right or [patience] is spent. Every wait,
/// the requests and the pauses between them, counts against one budget
/// measured by [elapsed] (a monotonic clock).
Future<VpsTunReadiness> vpsProbeTun(
  Uri? url, {
  required VpsTunGet get,
  required Duration Function() elapsed,
  Future<void> Function(Duration) sleep = _sleep,
  bool Function() gone = _never,
  Duration patience = _patience,
  Duration attempt = _try,
  Duration pause = _pause,
}) async {
  if (url == null) return VpsTunReadiness.unknown;
  final start = elapsed();
  Duration left() => patience - (elapsed() - start);
  while (!gone() && left() > Duration.zero) {
    final limit = left() < attempt ? left() : attempt;
    try {
      if (vpsTunAnswerOk(url, await get(url, limit).timeout(limit))) {
        return VpsTunReadiness.ready;
      }
    } catch (_) {}
    final rest = left();
    if (gone() || rest <= Duration.zero) break;
    await sleep(rest < pause ? rest : pause);
  }
  return VpsTunReadiness.notThrough;
}

Future<void> _sleep(Duration d) => Future<void>.delayed(d);

bool _never() => false;

final vpsTunReadyProvider = StreamProvider.autoDispose<VpsTunReadiness>((
  ref,
) async* {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    yield VpsTunReadiness.ready;
    return;
  }
  final on = ref.watch(isStartProvider) && !ref.watch(suspendProvider);
  final tun = ref.watch(patchClashConfigProvider.select((s) => s.tun.enable));
  final raw = ref.watch(patchClashConfigProvider.select((s) => s.testUrl));
  if (!on || !tun) {
    yield VpsTunReadiness.ready;
    return;
  }
  var gone = false;
  HttpClient? live;
  ref.onDispose(() {
    gone = true;
    live?.close(force: true);
  });
  final clock = Stopwatch()..start();
  Future<int> get(Uri url, Duration limit) async {
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = limit;
    live = client;
    // A slow step is cut off at the budget, not left running behind it.
    final cut = Timer(limit, () => client.close(force: true));
    try {
      final req = await client.getUrl(url);
      req.followRedirects = false;
      final res = await req.close();
      // The status is all we need; do not wait for a page body.
      unawaited(res.drain<void>().catchError((_) {}));
      return res.statusCode;
    } finally {
      cut.cancel();
      client.close(force: true);
      if (identical(live, client)) live = null;
    }
  }

  final url = vpsTunProbeUrl(raw);
  VpsTunReadiness? state;
  // After the last recheck, a network that comes back is told by the Core's
  // network reset: a stuck warning looks again then (#310).
  ref.listen(networkResetsProvider, (_, _) {
    if (state == VpsTunReadiness.notThrough && !gone) ref.invalidateSelf();
  });
  final first = await vpsProbeTun(
    url,
    get: get,
    elapsed: () => clock.elapsed,
    gone: () => gone,
  );
  if (gone) return;
  yield state = first;
  // Routes or DNS that settle later, or a network that comes back, should
  // turn the warning off without reconnecting.
  for (final wait in vpsTunRecheck) {
    if (state != VpsTunReadiness.notThrough) return;
    await Future<void>.delayed(wait);
    if (gone) return;
    final again = await vpsProbeTun(
      url,
      get: get,
      elapsed: () => clock.elapsed,
      gone: () => gone,
      patience: _try,
    );
    if (gone) return;
    if (again != state) yield state = again;
  }
});

/// Adapter names that look like another VPN's or proxy's virtual adapter.
final _tunLike = RegExp(
  r'sing-?box|wintun|wireguard|openvpn|clash|mihomo|v2ray|xray|hiddify|'
  r'nekoray|tailscale|zerotier|(^|[^a-z])(tun|tap|wg|utun)[ -]?\d*($|[^a-z])',
  caseSensitive: false,
);

/// The virtual adapters in [names] other than ours ([own]). Two TUNs up at
/// once can leave pages stuck (#84), so the home screen names them.
List<String> vpsOtherTunNames(Iterable<String> names, String own) => [
  for (final name in names)
    if (name.toLowerCase() != own.toLowerCase() && _tunLike.hasMatch(name))
      name,
]..sort();

final vpsOtherTunsProvider = FutureProvider.autoDispose<List<String>>((
  ref,
) async {
  final own = ref.watch(patchClashConfigProvider.select((s) => s.tun.device));
  try {
    final adapters = await NetworkInterface.list(includeLoopback: false);
    return vpsOtherTunNames(adapters.map((a) => a.name), own);
  } catch (_) {
    return const [];
  }
});
