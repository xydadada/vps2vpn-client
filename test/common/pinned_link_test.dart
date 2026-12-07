import 'package:fl_clash/common/link.dart';
import 'package:fl_clash/common/pinned_link.dart';
import 'package:flutter_test/flutter_test.dart';

const _pin = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _plain = 'http://203.0.113.7:43470/s/AbCdEf0123456789xyzQ?format=clash';
const _secure = 'https://203.0.113.7:43470/s/AbCdEf0123456789xyzQ?format=clash';
const _pinned = '$_secure#vps2vpn-pin=$_pin';

String _installConfig(Map<String, String> query) => Uri(
  scheme: 'vps2vpn',
  host: 'install-config',
  queryParameters: query,
).toString();

void main() {
  group('installConfigLink', () {
    test('takes the HTTPS address with its pin', () {
      expect(
        installConfigLink(_plain, {'pin': _pin, 'https_url': _secure}),
        _pinned,
      );
      expect(
        installConfigLink(_plain, {
          'pin': _pin.toUpperCase(),
          'https_url': '$_secure#elsewhere',
        }),
        _pinned,
      );
    });

    test('keeps url when the pin or the HTTPS address is unusable', () {
      for (final query in <Map<String, String>>[
        {},
        {'pin': _pin},
        {'https_url': _secure},
        {'pin': 'abc', 'https_url': _secure},
        {'pin': '${_pin}00', 'https_url': _secure},
        {'pin': _pin, 'https_url': _plain},
        {'pin': _pin, 'https_url': 'not a link'},
        {
          'pin': _pin,
          'https_url': _secure.replaceFirst('203.0.113.7', '198.51.100.1'),
        },
        {'pin': _pin, 'https_url': _secure.replaceFirst('43470', '443')},
      ]) {
        expect(installConfigLink(_plain, query), _plain, reason: '$query');
      }
      expect(
        installConfigLink('ftp://x', {'pin': _pin, 'https_url': _secure}),
        'ftp://x',
      );
    });

    test('QR codes and deep links import the pinned link', () {
      expect(
        profileUrlFromQrCodes([
          _installConfig({
            'url': _plain,
            'name': 'Ann',
            'pin': _pin,
            'https_url': _secure,
          }),
        ]),
        _pinned,
      );
      expect(
        profileUrlFromQrCodes([
          _installConfig({'url': _plain, 'name': 'Ann'}),
        ]),
        _plain,
      );
    });
  });

  group('linkPin', () {
    test('reads the pin of an HTTPS link only', () {
      expect(linkPin(_pinned), _pin);
      expect(linkPin(' $_pinned '), _pin);
      expect(linkPin(_secure), isNull);
      expect(linkPin('$_secure#usage'), isNull);
      expect(linkPin('$_secure#vps2vpn-pin=abc'), isNull);
      expect(linkPin('$_plain#vps2vpn-pin=$_pin'), isNull);
      expect(linkPin('vps2vpn://x#vps2vpn-pin=$_pin'), isNull);
      expect(linkPin(''), isNull);
    });

    test('pinnedLink refuses what it cannot pin', () {
      expect(pinnedLink(_secure, _pin), _pinned);
      expect(pinnedLink(_plain, _pin), isNull);
      expect(pinnedLink(_secure, 'abc'), isNull);
      expect(pinnedLink('https://', _pin), isNull);
    });
  });

  group('carryLinkPin', () {
    const rotated =
        'http://203.0.113.7:43470/s/ZyXwVu9876543210abcD?format=clash';
    const rotatedSecure =
        'https://203.0.113.7:43470/s/ZyXwVu9876543210abcD?format=clash';

    test('a new link from a pinned panel keeps HTTPS and the pin', () {
      expect(
        carryLinkPin(_pinned, rotated),
        '$rotatedSecure#vps2vpn-pin=$_pin',
      );
      expect(
        carryLinkPin(_pinned, rotatedSecure),
        '$rotatedSecure#vps2vpn-pin=$_pin',
      );
    });

    test('leaves the link alone otherwise', () {
      expect(carryLinkPin(_plain, rotated), rotated);
      expect(carryLinkPin('', rotated), rotated);
      const own =
          '$rotatedSecure#vps2vpn-pin=cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
      expect(carryLinkPin(_pinned, own), own);
      expect(
        carryLinkPin(_pinned, 'http://203.0.113.7/s/x'),
        'http://203.0.113.7/s/x',
      );
      expect(carryLinkPin(_pinned, 'not a link'), 'not a link');
    });
  });

  test('shareableLink gives other apps the plain-HTTP twin', () {
    expect(shareableLink(_pinned), _plain);
    expect(shareableLink(_plain), _plain);
    expect(shareableLink(_secure), _secure);
    expect(
      shareableLink('https://203.0.113.7/s/x#vps2vpn-pin=$_pin'),
      'http://203.0.113.7:443/s/x',
    );
  });
}
