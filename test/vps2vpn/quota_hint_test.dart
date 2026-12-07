// A paused or slowed account says when its data comes back and where to ask
// for more, instead of "contact the admin" or a "renewal" a self-hosted VPN
// does not have.
import 'package:fl_clash/vps2vpn/account.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  test('features.requests is read, and off when the panel does not send it', () {
    expect(
      VpsMember.fromJson({
        'features': {'requests': true},
      }).requests,
      isTrue,
    );
    expect(
      VpsMember.fromJson({
        'features': {'requests': 'yes'},
      }).requests,
      isFalse,
    );
    expect(VpsMember.fromJson({}).requests, isFalse);
  });

  Future<String> hint(WidgetTester tester, String lang, VpsMember? m) async {
    var out = '';
    await tester.pumpWidget(
      TestApp(
        includeNavigatorKey: false,
        locale: Locale(lang),
        child: Builder(
          builder: (context) {
            out = vpsAccountBlockHint(
              context,
              VpsAccountBlock.quota,
              member: m,
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return out;
  }

  VpsMember member({String? reset, bool requests = false}) =>
      VpsMember.fromJson({
        'name': 'Ann',
        'enabled': false,
        'disabled_reason': 'quota',
        'quota_gb': 10,
        'next_reset_day': ?reset,
        'features': {'requests': requests},
      });

  testWidgets('a quota pause names the reset day and the member center', (
    tester,
  ) async {
    final both = await hint(
      tester,
      'zh',
      member(reset: '2026-12-15', requests: true),
    );
    expect(both, contains('重置后自动恢复'));
    expect(both, contains('会员中心申请增加流量'));
    expect(both, isNot(contains('续费')));
    final resetOnly = await hint(tester, 'zh', member(reset: '2026-12-15'));
    expect(resetOnly, contains('重置后自动恢复'));
    expect(resetOnly, isNot(contains('会员中心')));
    final noReset = await hint(tester, 'zh', member(reset: '', requests: true));
    expect(noReset, contains('会员中心申请增加流量'));
    final neither = await hint(tester, 'en', member(reset: ''));
    expect(neither, contains('ask the admin'));
    // an older panel that answered nothing about the account
    expect(await hint(tester, 'en', null), contains('Ask the admin'));
  });
}
