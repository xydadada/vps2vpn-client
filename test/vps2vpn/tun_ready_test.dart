import 'dart:async';

import 'package:fl_clash/vps2vpn/tun_ready.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake clock that only moves when the probe waits or a fake request takes
/// time, so budgets are exact and no test touches the network.
class _Clock {
  var now = Duration.zero;
  Duration elapsed() => now;
  Future<void> sleep(Duration d) async => now += d;
}

void main() {
  final g204 = Uri.parse('https://probe.example/generate_204');
  final page = Uri.parse('https://probe.example/health');

  group('answers', () {
    test('a 204 URL must answer exactly 204', () {
      expect(vpsTunAnswerOk(g204, 204), isTrue);
      for (final s in [200, 301, 302, 401, 403, 404, 503]) {
        expect(vpsTunAnswerOk(g204, s), isFalse, reason: '$s');
      }
    });

    test('another URL must answer 2xx; redirects and errors fail', () {
      expect(vpsTunAnswerOk(page, 200), isTrue);
      expect(vpsTunAnswerOk(page, 204), isTrue);
      for (final s in [302, 401, 403, 404, 500, 503]) {
        expect(vpsTunAnswerOk(page, s), isFalse, reason: '$s');
      }
    });

    test('only http(s) URLs with a host can be probed', () {
      expect(vpsTunProbeUrl('https://probe.example/generate_204'), isNotNull);
      for (final raw in ['', 'not a url', 'ftp://probe.example/', '/x']) {
        expect(vpsTunProbeUrl(raw), isNull, reason: raw);
      }
    });
  });

  group('probe', () {
    test('no valid URL is unknown, never ready', () async {
      final c = _Clock();
      final r = await vpsProbeTun(
        null,
        get: (_, _) async => 204,
        elapsed: c.elapsed,
        sleep: c.sleep,
      );
      expect(r, VpsTunReadiness.unknown);
    });

    test('a right answer is ready at once', () async {
      final c = _Clock();
      var calls = 0;
      final r = await vpsProbeTun(
        g204,
        get: (_, _) async {
          calls++;
          return 204;
        },
        elapsed: c.elapsed,
        sleep: c.sleep,
      );
      expect(r, VpsTunReadiness.ready);
      expect(calls, 1);
    });

    test('a portal page is not through, and the retries pause', () async {
      final c = _Clock();
      var calls = 0;
      final r = await vpsProbeTun(
        g204,
        get: (_, _) async {
          calls++;
          c.now += const Duration(milliseconds: 100);
          return 200;
        },
        elapsed: c.elapsed,
        sleep: c.sleep,
      );
      expect(r, VpsTunReadiness.notThrough);
      // 15 s of 0.1 s requests and 0.75 s pauses: no tight loop.
      expect(calls, lessThanOrEqualTo(18));
      expect(c.now, const Duration(seconds: 15));
    });

    test('it recovers when a later try gets through', () async {
      final c = _Clock();
      var calls = 0;
      final r = await vpsProbeTun(
        g204,
        get: (_, _) async =>
            ++calls < 3 ? throw const SocketExceptionLike() : 204,
        elapsed: c.elapsed,
        sleep: c.sleep,
      );
      expect(r, VpsTunReadiness.ready);
      expect(calls, 3);
    });

    test('slow steps never stretch past the whole budget', () async {
      final c = _Clock();
      final limits = <Duration>[];
      final r = await vpsProbeTun(
        g204,
        get: (_, limit) async {
          limits.add(limit);
          c.now += limit; // every request uses all the time it was given
          throw TimeoutException('slow');
        },
        elapsed: c.elapsed,
        sleep: c.sleep,
        patience: const Duration(seconds: 8),
      );
      expect(r, VpsTunReadiness.notThrough);
      expect(c.now, const Duration(seconds: 8));
      expect(limits.first, const Duration(seconds: 3));
      // The last try only gets what is left of the 8 s.
      expect(limits.last, lessThan(const Duration(seconds: 3)));
    });

    test('a hung request is cut off at its limit', () async {
      var calls = 0;
      final clock = Stopwatch()..start();
      final r = await vpsProbeTun(
        g204,
        get: (_, _) {
          calls++;
          return Completer<int>().future; // never answers
        },
        elapsed: () => clock.elapsed,
        sleep: (_) async {},
        patience: const Duration(milliseconds: 300),
        attempt: const Duration(milliseconds: 100),
      );
      expect(r, VpsTunReadiness.notThrough);
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
      expect(calls, greaterThanOrEqualTo(2));
    });

    test('it stops as soon as it is no longer wanted', () async {
      final c = _Clock();
      var calls = 0;
      var gone = false;
      final r = await vpsProbeTun(
        g204,
        get: (_, _) async {
          calls++;
          gone = true;
          return 503;
        },
        elapsed: c.elapsed,
        sleep: c.sleep,
        gone: () => gone,
      );
      expect(r, VpsTunReadiness.notThrough);
      expect(calls, 1);
    });
  });

  test('other VPN adapters are named, ours and plain ones are not', () {
    expect(
      vpsOtherTunNames([
        'Ethernet',
        'Wi-Fi',
        'vps2vpn',
        'sing-box',
        'wintun',
        'WireGuard Tunnel',
        'tun0',
        'Bluetooth Network Connection',
        'Tunnel adapter Teredo',
      ], 'vps2vpn'),
      ['WireGuard Tunnel', 'sing-box', 'tun0', 'wintun'],
    );
    expect(vpsOtherTunNames(['Ethernet', 'VPS2VPN'], 'vps2vpn'), isEmpty);
  });

  test('later checks are sparse and end', () {
    expect(
      vpsTunRecheck.first,
      greaterThanOrEqualTo(const Duration(seconds: 10)),
    );
    for (var i = 1; i < vpsTunRecheck.length; i++) {
      expect(vpsTunRecheck[i], greaterThanOrEqualTo(vpsTunRecheck[i - 1]));
    }
    expect(vpsTunRecheck.length, lessThanOrEqualTo(8));
  });
}

class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
}
