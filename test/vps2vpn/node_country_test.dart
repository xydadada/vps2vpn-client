import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/servers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a node name names its country, in Chinese or as a code', () {
    expect(vpsGuessCountry('新加坡 Hysteria2'), 'SG');
    expect(vpsGuessCountry('美国 REALITY'), 'US');
    expect(vpsGuessCountry('jp-reality'), 'JP');
    expect(vpsGuessCountry('HK 01'), 'HK');
    expect(vpsGuessCountry('AI JP'), 'JP');
    expect(vpsGuessCountry('AI-SG-01'), 'SG');
    expect(vpsGuessCountry('IN Mumbai'), 'IN');
  });

  test('the longer word wins, and cities and traditional names count', () {
    expect(vpsGuessCountry('印度尼西亚 01'), 'ID');
    expect(vpsGuessCountry('印度 01'), 'IN');
    expect(vpsGuessCountry('洛杉矶 · 5×'), 'US');
    expect(vpsGuessCountry('東京 Reality'), 'JP');
    expect(vpsGuessCountry('臺灣 HiNet'), 'TW');
    expect(vpsGuessCountry('美國 02'), 'US');
    expect(vpsGuessCountry('澳门'), 'MO');
    expect(vpsGuessCountry('澳大利亚 悉尼'), 'AU');
  });

  test('a panel without flags names places in English', () {
    expect(vpsGuessCountry('Singapore'), 'SG');
    expect(vpsGuessCountry('Singapore2 ×2 Hysteria2'), 'SG');
    expect(vpsGuessCountry('my line in Tokyo'), 'JP');
    expect(vpsGuessCountry('Los Angeles ×5 Reality'), 'US');
    expect(vpsGuessCountry('LA ×5'), 'US');
    expect(vpsGuessCountry('sydney Hysteria2 IPv6'), 'AU');
    expect(vpsGuessCountry('Hong  Kong 02'), 'HK');
    expect(vpsGuessCountry('Atlanta'), isNull);
    expect(vpsGuessCountry('Sydneyside'), isNull);
  });

  test('English names the place a node name starts with', () {
    expect(vpsPlaceEn('洛杉矶'), 'Los Angeles');
    expect(vpsPlaceEn('日本 Reality'), 'Japan Reality');
    expect(vpsPlaceEn('首尔 2'), 'Seoul 2');
    expect(vpsPlaceEn('美国'), 'United States');
    expect(vpsPlaceEn('美国 Hysteria2'), 'US Hysteria2');
    expect(vpsPlaceEn('洛杉矶高速'), '洛杉矶高速');
    expect(vpsPlaceEn('自动选择'), '自动选择');
  });

  test('no country when the name does not say one', () {
    expect(vpsGuessCountry('智能线路'), isNull);
    expect(vpsGuessCountry('Hysteria2'), isNull);
    // Letters inside a word are not a code.
    expect(vpsGuessCountry('sgp-usa'), isNull);
    // Home is not an exit.
    expect(vpsGuessCountry('CN relay'), isNull);
    // Everyday words are not codes.
    expect(vpsGuessCountry('my line in box 3'), isNull);
    expect(vpsGuessCountry('id 3'), isNull);
  });

  test('a rate suffix and a flag emoji come off the name', () {
    expect(vpsNodeName('🇹🇼 台湾 · 5.0x'), (name: '台湾', rate: 5.0));
    expect(vpsNodeName('🇸🇬 新加坡(移动优化) · 2.0x'), (
      name: '新加坡(移动优化)',
      rate: 2.0,
    ));
    expect(vpsNodeName('香港 [0.5x]'), (name: '香港', rate: 0.5));
    expect(vpsNodeName('日本 x2'), (name: '日本', rate: 2.0));
    expect(vpsNodeName('美国 3倍'), (name: '美国', rate: 3.0));
    expect(vpsNodeName('韩国 倍率:1.5'), (name: '韩国', rate: 1.5));
    expect(vpsNodeName('🇹🇼 台湾 ×5'), (name: '台湾', rate: 5.0));
    expect(vpsNodeName('新加坡2'), (name: '新加坡2', rate: null));
    expect(vpsNodeName('[2x] 香港 01'), (name: '香港 01', rate: 2.0));
    expect(vpsNodeName('日本【倍率:3】IPLC'), (name: '日本 IPLC', rate: 3.0));
    expect(vpsNodeName('JP 02 [IEPL]'), (name: 'JP 02 [IEPL]', rate: null));
    expect(vpsNodeName('Box2'), (name: 'Box2', rate: null));
    expect(vpsNodeName('🇯🇵'), (name: '🇯🇵', rate: null));
  });

  test('an overflowing rate suffix remains a plain node name', () {
    final digits = List.filled(400, '9').join();
    final name = 'Example ×$digits Hysteria2';
    expect(vpsNodeName(name), (name: name, rate: null));
  });

  test('large finite billing rates are not narrowed to int64', () {
    expect(vpsRateText(1e100), '×1e+100');
    expect(vpsRateText(0), '×0');
    expect(vpsRateText(2), '×2');
    expect(vpsRateText(0.5), '×0.5');
  });

  test('a node reads without its country code, its rate as ×', () {
    expect(vpsNodeShown('us 洛杉矶 · 5.0x'), (name: '洛杉矶', code: 'US', rate: 5.0));
    expect(vpsNodeShown('US-LA'), (name: 'LA', code: 'US', rate: null));
    expect(vpsNodeShown('jp东京 1x'), (name: '东京', code: 'JP', rate: 1.0));
    expect(vpsNodeShown('🇺🇸 洛杉矶'), (name: '洛杉矶', code: 'US', rate: null));
    expect(vpsNodeShown('sg'), (name: '', code: 'SG', rate: null));
    expect(vpsNodeShown('Hysteria2'), (
      name: 'Hysteria2',
      code: null,
      rate: null,
    ));
  });

  test('unrepresentable rate suffix stays ordinary node text', () {
    final rate = List.filled(400, '9').join();
    for (final suffix in [' ×$rate', ' ×$rate Hysteria2']) {
      final raw = 'Tokyo$suffix';
      final parsed = vpsNodeName(raw);
      expect(parsed.rate, isNull);
      expect(parsed.name, raw);
    }
  });

  test('large finite rates do not clamp to the integer range', () {
    final rate = double.parse('1${List.filled(100, '0').join()}');
    expect(vpsRateText(rate), '×$rate');
    expect(vpsRateText(5), '×5');
    expect(vpsRateText(0.5), '×0.5');
    for (final invalid in [
      double.infinity,
      double.negativeInfinity,
      double.nan,
    ]) {
      expect(vpsRateText(invalid), '?×');
    }
  });

  test("our panel's rate before the protocol comes off too", () {
    expect(vpsNodeName('美国 ×2 Hysteria2'), (name: '美国 Hysteria2', rate: 2.0));
    expect(vpsNodeName('Tokyo ×0.5 Reality'), (
      name: 'Tokyo Reality',
      rate: 0.5,
    ));
    expect(vpsNodeName('日本 TUIC'), (name: '日本 TUIC', rate: null));
    expect(vpsNodeName('SG ×2 Reality IPv6'), (
      name: 'SG Reality IPv6',
      rate: 2.0,
    ));
  });

  test('a name that says its protocol', () {
    expect(vpsNameSaysProtocol('日本 Hysteria2', 'hysteria2'), isTrue);
    expect(vpsNameSaysProtocol('JP · Reality', 'vless'), isTrue);
    expect(vpsNameSaysProtocol('SG-HY2', 'hysteria2'), isTrue);
    expect(vpsNameSaysProtocol('新加坡 01', 'tuic'), isFalse);
    expect(vpsNameSaysProtocol('Russia', 'ss'), isFalse);
  });

  test('nodes of one region stay apart', () {
    final names = {
      for (final n in ['🇸🇬 新加坡', '🇸🇬 新加坡2', '🇸🇬 新加坡(移动优化) · 2.0x'])
        vpsNodeName(n).name,
    };
    expect(names, hasLength(3));
  });

  test("the smart line's server, past its hidden rate tiers", () {
    Group group(String name, String now) =>
        Group(type: GroupType.URLTest, name: name, now: now);
    final groups = [
      group(vpsSmartGroupName, vpsDearGroupName),
      group(vpsDearGroupName, 'TW · 5.0x'),
    ];
    expect(vpsServerNow(groups, groups.first), 'TW · 5.0x');
    expect(vpsServerNow(groups, group('Proxy', 'SG')), 'SG');
    expect(vpsServerNow(groups, null), isNull);
  });

  test('a flag emoji names the country first', () {
    expect(vpsGuessCountry('🇹🇼 台湾 · 5.0x'), 'TW');
    expect(vpsGuessCountry('🇭🇰 Hong Kong 01'), 'HK');
    expect(vpsGuessCountry('🇸🇬 新加坡(移动优化) · 2.0x'), 'SG');
  });
}
