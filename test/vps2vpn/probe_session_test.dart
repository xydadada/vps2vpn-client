import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/diagnose.dart';
import 'package:fl_clash/vps2vpn/home.dart' show vpsMainGroupProvider;
import 'package:fl_clash/vps2vpn/probe_session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// #178: a manual check belongs to the subscription, node and Core it
/// started under.
const _a = Profile(
  id: 1,
  label: 'A',
  url: 'https://198.51.100.1/a',
  autoUpdateDuration: Duration.zero,
);
const _b = Profile(
  id: 2,
  label: 'B',
  url: 'https://198.51.100.1/b',
  autoUpdateDuration: Duration.zero,
);

final _profile = NotifierProvider<_Pick, Profile?>(_Pick.new);

class _Pick extends Notifier<Profile?> {
  @override
  Profile? build() => _a;
  void pick(Profile? profile) => state = profile;
}

void main() {
  ProviderContainer build() {
    final container = ProviderContainer(
      overrides: [
        currentProfileProvider.overrideWith((ref) => ref.watch(_profile)),
        vpsMainGroupProvider.overrideWithValue(null),
        isStartProvider.overrideWithValue(true),
        suspendProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the same session keeps its ticket', () {
    final c = build();
    final ticket = vpsProbeTicket(c.read);
    expect(vpsProbeStill(c.read, ticket), isTrue);
  });

  test('another subscription ends it', () {
    final c = build();
    final ticket = vpsProbeTicket(c.read);
    c.read(_profile.notifier).pick(_b);
    expect(vpsProbeStill(c.read, ticket), isFalse);
  });

  test('away and back again still ends it', () {
    final c = build();
    final ticket = vpsProbeTicket(c.read);
    c.read(_profile.notifier).pick(_b);
    c.read(vpsProbeOwnerProvider);
    c.read(_profile.notifier).pick(_a);
    expect(c.read(vpsProbeOwnerProvider), ticket.owner);
    expect(vpsProbeStill(c.read, ticket), isFalse);
  });

  test('a refreshed subscription ends it', () {
    final c = build();
    final ticket = vpsProbeTicket(c.read);
    c
        .read(_profile.notifier)
        .pick(_a.copyWith(lastUpdateDate: DateTime.utc(2026, 11, 30)));
    expect(vpsProbeStill(c.read, ticket), isFalse);
  });

  test('a diagnosis made under A is not attached under B', () {
    final c = build();
    final ticket = vpsProbeTicket(c.read);
    vpsLastDiagnosis.value = (
      at: DateTime.now(),
      legs: {VpsLeg.network: VpsLegState.ok},
      ticket: ticket,
    );
    addTearDown(() => vpsLastDiagnosis.value = null);
    expect(vpsProbeStill(c.read, vpsLastDiagnosis.value!.ticket), isTrue);
    c.read(_profile.notifier).pick(_b);
    expect(vpsProbeStill(c.read, vpsLastDiagnosis.value!.ticket), isFalse);
  });
}
