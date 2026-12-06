import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Profile _sub(int id, String url) =>
    Profile(id: id, label: 'p$id', url: url, autoUpdateDuration: Duration.zero);

/// #217: a panel request trusts the pins of the subscription that panel
/// belongs to, not of whichever subscription is picked now.
void main() {
  const tokenA = 'AAAAAAAAAAAAAAAAAAAA';
  const tokenA2 = 'CCCCCCCCCCCCCCCCCCCC';
  const tokenB = 'BBBBBBBBBBBBBBBBBBBB';
  final a = _sub(1, 'https://panel-a.example:8443/s/$tokenA');
  final b = _sub(2, 'https://panel-b.example/s/$tokenB');
  final third = _sub(3, 'https://subs.example/clash.yaml');
  Uri api(String url) => vpsApiBase(url)!;

  test('the subscription of that very link', () {
    expect(vpsPanelSourceProfile([b, a, third], api(a.url)), a);
    expect(vpsPanelSourceProfile([a, b, third], api(b.url)), b);
  });

  test('another link of the same panel when that one was replaced', () {
    final replaced = api('https://panel-a.example:8443/s/$tokenA2');
    expect(vpsPanelSourceProfile([b, a], replaced), a);
  });

  test('no subscription of that panel: nothing to borrow', () {
    expect(
      vpsPanelSourceProfile([b, third], api(a.url)),
      isNull,
      reason: 'B is picked, but its pins do not vouch for panel A',
    );
    final otherPort = api('https://panel-a.example:9443/s/$tokenA');
    expect(vpsPanelSourceProfile([a, b], otherPort), isNull);
  });

  test('the pin the import link carried is the one trusted', () async {
    final pin = 'ab' * 32;
    final pinned = _sub(
      4,
      'https://203.0.113.7:43470/s/$tokenA?format=clash#vps2vpn-pin=$pin',
    );
    final container = ProviderContainer(
      overrides: [currentProfileProvider.overrideWithValue(pinned)],
    );
    addTearDown(container.dispose);

    expect(await container.read(vpsPanelPinsProvider.future), {pin});
  });

  test('a link without a pin falls back to the subscription', () async {
    final container = ProviderContainer(
      overrides: [currentProfileProvider.overrideWithValue(a)],
    );
    addTearDown(container.dispose);

    expect(await container.read(vpsPanelPinsProvider.future), isEmpty);
  });
}
