import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/vps2vpn/claude_check.dart';
import 'package:fl_clash/vps2vpn/exit_check.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const hk = IpInfo(ip: '203.0.113.10', countryCode: 'HK');
  const us = IpInfo(ip: '198.51.100.20', countryCode: 'US');
  const usAgain = IpInfo(ip: '198.51.100.20', countryCode: 'US');
  const other = IpInfo(ip: '192.0.2.30', countryCode: 'US');

  test("Claude's own exit wins over the general one", () {
    expect(
      vpsClaudeExit(hk, {'claude.ai': us, 'api.anthropic.com': usAgain}),
      us,
    );
    expect(vpsClaudeExit(hk, {'claude.ai': us, 'api.anthropic.com': null}), us);
  });

  test('without one Claude exit the general exit stands', () {
    expect(vpsClaudeExit(hk, null), hk);
    expect(vpsClaudeExit(hk, const {}), hk);
    expect(vpsClaudeExit(hk, {'claude.ai': null}), hk);
    expect(
      vpsClaudeExit(hk, {'claude.ai': us, 'api.anthropic.com': other}),
      hk,
    );
  });

  test('one address written two ways is the same address', () {
    expect(vpsSameIp('2001:db8:0:0::1', '2001:DB8::1'), isTrue);
    expect(vpsSameIp('203.0.113.1', '203.0.113.1'), isTrue);
    expect(vpsSameIp('2001:db8::1', '2001:db8::2'), isFalse);
    expect(vpsSameIp('203.0.113.1', '203.0.113.2'), isFalse);
  });
}
