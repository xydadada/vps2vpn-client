import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:fl_clash/common/pinned_link.dart';
import 'package:fl_clash/common/request.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _SocketOverrides extends HttpOverrides {}

Future<T> _localSocket<T>(Future<T> Function() call) =>
    HttpOverrides.runWithHttpOverrides(call, _SocketOverrides());

void main() {
  late HttpServer server;
  late String fingerprint;
  late List<String> paths;

  setUp(() async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    globalState.container = container;
    globalState.packageInfo = PackageInfo(
      appName: 'vps2vpn',
      packageName: 'test.vps2vpn',
      version: '1.0.0',
      buildNumber: '1',
    );
    final certificate = await File(
      'test/fixtures/panel/localhost.cert.pem',
    ).readAsString();
    final key = await File(
      'test/fixtures/panel/localhost.key.pem',
    ).readAsBytes();
    final der = base64Decode(
      certificate
          .replaceAll('-----BEGIN CERTIFICATE-----', '')
          .replaceAll('-----END CERTIFICATE-----', '')
          .replaceAll(RegExp(r'\s'), ''),
    );
    fingerprint = sha256.convert(der).toString();
    final context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(certificate))
      ..usePrivateKeyBytes(key);
    server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    paths = [];
    server.listen((request) async {
      paths.add(request.uri.toString());
      if (request.uri.path.endsWith('/moved')) {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, 'http://127.0.0.1:9/x');
      } else {
        request.response.write('proxies: []');
      }
      await request.response.close();
    }, onError: (Object _) {});
  });

  tearDown(() => server.close(force: true));

  String link(String path) => 'https://127.0.0.1:${server.port}$path';

  test('a pinned link downloads from the certificate it names', () async {
    final response = await _localSocket(
      () => Request().getSubscriptionResponse(
        pinnedLink(link('/s/a?format=clash'), fingerprint)!,
      ),
    );

    expect(utf8.decode(response.data!), 'proxies: []');
    expect(paths, ['/s/a?format=clash']);
  });

  test('another certificate is refused', () async {
    final other = sha256.convert(utf8.encode('other')).toString();
    await expectLater(
      _localSocket(
        () => Request().getSubscriptionResponse(
          pinnedLink(link('/s/a'), other)!,
        ),
      ),
      throwsA(isA<DioException>()),
    );
    expect(paths, isEmpty);
  });

  test('without a pin the self-signed certificate is refused', () async {
    await expectLater(
      _localSocket(() => Request().getSubscriptionResponse(link('/s/a'))),
      throwsA(isA<DioException>()),
    );
    expect(paths, isEmpty);
  });

  test('a pinned download follows no redirect', () async {
    await expectLater(
      _localSocket(
        () => Request().getSubscriptionResponse(
          pinnedLink(link('/s/moved'), fingerprint)!,
        ),
      ),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.badResponse,
        ),
      ),
    );
    expect(paths, ['/s/moved']);
  });

  test('certificateMatchesPin compares the DER digest', () {
    final der = utf8.encode('certificate');
    expect(certificateMatchesPin(der, sha256.convert(der).toString()), isTrue);
    expect(certificateMatchesPin(der, '00' * 32), isFalse);
  });

  test('downloadTarget never sends the fragment', () {
    expect(
      downloadTarget('https://203.0.113.7:1/s/a?x=1#vps2vpn-pin=ab').uri
          .toString(),
      'https://203.0.113.7:1/s/a?x=1',
    );
  });
}
