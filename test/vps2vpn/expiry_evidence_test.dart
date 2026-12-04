import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/service_status.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/account.dart';
import 'package:fl_clash/vps2vpn/devices.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/tun_ready.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _Ips extends OutboundIpProbe {
  @override
  RoutedProbeState<String, IpInfo> build() => const RoutedProbeState();

  @override
  void watch(String target) {}

  @override
  void unwatch(String target) {}
}

class _Services extends ServiceStatus {
  @override
  RoutedProbeState<ServiceTarget, ServiceCheck> build() =>
      const RoutedProbeState();

  @override
  void watch(ServiceTarget target) {}

  @override
  void unwatch(ServiceTarget target) {}
}

class _Removed extends VpsRemoved {
  @override
  Set<int> build() => const {};
}

void main() {
  test('first-use duration accepts only the server integer range', () {
    for (final raw in [null, -1, 0, 3651, 30.5, '30', true]) {
      expect(VpsMember.fromJson({'expire_after_days': raw}).expireAfterDays, 0);
    }
    for (final raw in [1, 30, 3650]) {
      expect(
        VpsMember.fromJson({'expire_after_days': raw}).expireAfterDays,
        raw,
      );
    }
  });

  for (final locale in ['en', 'zh']) {
    for (final home in [false, true]) {
      testWidgets(
        'first-use activation on ${home ? 'home' : 'account'}, $locale',
        (tester) async {
          tester.view.physicalSize = const Size(1100, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          const profile = Profile(id: 1, autoUpdateDuration: Duration.zero);
          var member = VpsMember.fromJson({
            'name': 'Example account',
            'enabled': true,
            'expire_after_days': 30,
            'expire_at': 0,
            'expire_day': '',
          });
          final container = ProviderContainer(
            overrides: [
              profilesProvider.overrideWith(() => TestProfiles([profile])),
              currentProfileProvider.overrideWithValue(profile),
              currentGroupsStateProvider.overrideWithValue(
                const GroupsState(value: []),
              ),
              isStartProvider.overrideWithValue(false),
              outboundIpProbeProvider.overrideWith(_Ips.new),
              serviceStatusProvider.overrideWith(_Services.new),
              vpsRemovedProvider.overrideWith(_Removed.new),
              vpsTunReadyProvider.overrideWith(
                (ref) => Stream.value(VpsTunReadiness.ready),
              ),
              vpsMemberProvider.overrideWith(
                (ref) async => VpsMemberResult(member: member),
              ),
            ],
          );
          addTearDown(container.dispose);
          globalState.container = container;
          await container.read(vpsMemberProvider.future);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: TestApp(
                includeNavigatorKey: false,
                locale: Locale(locale),
                child: home
                    ? const VpsHomePage()
                    : const SingleChildScrollView(child: VpsAccountCard()),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          final pending = locale == 'en'
              ? (home
                    ? '30 days from first use'
                    : 'Expires 30 days after first use')
              : (home ? '首次使用后 30 天' : '首次使用后 30 天到期');
          expect(find.text(pending), findsOneWidget);
          expect(
            find.text(locale == 'en' ? 'Never expires' : '长期有效'),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
          final day = DateTime.now().add(const Duration(days: 30));
          member = VpsMember(
            name: 'Example account',
            enabled: true,
            expireAfterDays: 30,
            expireAt: day,
            expireDay: VpsDay(DateTime(day.year, day.month, day.day)),
          );
          container.invalidate(vpsMemberProvider);
          await container.read(vpsMemberProvider.future);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text(pending), findsNothing);
          final context = tester.element(
            find.byType(home ? VpsHomePage : VpsAccountCard),
          );
          final label = find.text(
            vpsMemberExpiryText(context, member, withDate: !home)!,
          );
          expect(
            home
                ? find.descendant(
                    of: find.byType(VpsRollingText),
                    matching: label,
                  )
                : label,
            findsOneWidget,
          );
          if (home) {
            // The panel's date is the value; the tile does not repeat it.
            final date = vpsDateText(context, member.expireDay!.date!);
            expect(
              find.text(locale == 'en' ? 'Until $date' : '$date到期'),
              locale == 'en' ? findsNothing : findsOneWidget,
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
    testWidgets('expiry evidence and first-use plans, $locale', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        TestApp(
          includeNavigatorKey: false,
          locale: Locale(locale),
          child: Builder(
            builder: (value) {
              context = value;
              return const SizedBox();
            },
          ),
        ),
      );
      final now = DateTime.utc(2026, 12, 2, 1);
      final future = now.add(const Duration(hours: 7));
      final member = VpsMember(
        name: 'Test account',
        enabled: true,
        expireAt: future,
        expireDay: VpsDay(DateTime(2026, 12, 1)),
        expireAfterDays: 30,
      );
      final futureLabel = vpsMemberExpiryText(context, member, now: now);
      expect(futureLabel, locale == 'en' ? 'Expires on Dec 1' : '12月1日到期');
      expect(
        vpsMemberExpiryText(context, member, now: future),
        locale == 'en' ? 'Expired' : '已到期',
      );
      final dateOnly = VpsMember(
        name: 'Test account',
        enabled: true,
        expireDay: VpsDay(DateTime(2026, 1, 1)),
      );
      expect(
        vpsMemberExpiryText(context, dateOnly, now: now),
        locale == 'en' ? 'Expires on Jan 1' : '1月1日到期',
      );
      for (final days in [1, 30, 3650]) {
        final pending = VpsMember.fromJson({
          'expire_at': 0,
          'expire_day': '',
          'expire_after_days': days,
        });
        expect(
          vpsMemberExpiryText(context, pending, withDate: true, now: now),
          locale == 'en'
              ? 'Expires $days ${days == 1 ? 'day' : 'days'} after first use'
              : '首次使用后 $days 天到期',
        );
        expect(vpsMemberExpiryDate(pending), isNull);
      }
      final permanent = VpsMember.fromJson({
        'expire_at': 0,
        'expire_day': '',
        'expire_after_days': 0,
      });
      expect(
        vpsMemberExpiryText(context, permanent, now: now),
        locale == 'en' ? 'Never expires' : '长期有效',
      );
      final legacy = VpsMember(name: 'Test', enabled: true, expireAt: future);
      expect(
        vpsMemberExpiryText(context, legacy, now: now),
        vpsExpiryText(context, future, now: now),
      );
    });
  }
}
