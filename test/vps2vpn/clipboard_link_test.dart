import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  bool offered(String link) => vpsLooksLikeSubscription(link, link);

  test('any provider\'s subscription is offered, not only ours', () {
    expect(
      offered('https://panel.example.com/api/v1/client/subscribe?token=abc'),
      isTrue,
    );
    expect(offered('https://example.net/link/abc?clash=1'), isTrue);
    expect(offered('https://example.org/files/config.yaml'), isTrue);
    expect(offered('https://example.org/sub?target=clash&url=x'), isTrue);
  });

  test('an ordinary web address is no offer', () {
    expect(offered('https://example.com/news'), isFalse);
    expect(offered('https://example.com/'), isFalse);
    expect(offered('ftp://example.com/sub'), isFalse);
  });

  group('vpsProfileWithLink', () {
    Profile profile(int id, String url) => Profile(
      id: id,
      type: ProfileType.url,
      url: url,
      autoUpdateDuration: Duration.zero,
    );
    const token = 'abcdefghijklmnopqrst';
    final ours = profile(1, 'https://panel.example.com:8443/s/$token');
    final other = profile(2, 'https://example.net/link/abc?clash=1');
    final profiles = [other, ours];

    test('the member centre\'s link finds the account already here', () {
      // what the page hands the app: http or https, with ?format=clash
      for (final link in [
        'https://panel.example.com:8443/s/$token?format=clash',
        'http://panel.example.com:8443/s/$token?format=clash',
        'https://panel.example.com:8443/s/$token/',
      ]) {
        expect(vpsProfileWithLink(profiles, link), same(ours), reason: link);
      }
    });

    test('another account, port or host is a new subscription', () {
      expect(
        vpsProfileWithLink(
          profiles,
          'https://panel.example.com:8443/s/zyxwvutsrqponmlkjihg',
        ),
        isNull,
      );
      expect(
        vpsProfileWithLink(profiles, 'https://panel.example.com/s/$token'),
        isNull,
      );
      expect(
        vpsProfileWithLink(profiles, 'https://other.example.com:8443/s/$token'),
        isNull,
      );
    });

    test('other providers match only the same link', () {
      expect(
        vpsProfileWithLink(profiles, ' https://example.net/link/abc?clash=1 '),
        same(other),
      );
      expect(
        vpsProfileWithLink(profiles, 'https://example.net/link/abc?clash=2'),
        isNull,
      );
      expect(vpsProfileWithLink([profile(3, '')], ''), isNull);
    });
  });
}
