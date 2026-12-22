import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/stale_refresh.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_profiles.dart';

class _Downloads extends ProfilesAction {
  final attempts = <Completer<bool>>[];

  @override
  Future<bool> updateProfileApplied(Profile profile) {
    final download = Completer<bool>();
    attempts.add(download);
    return download.future;
  }
}

class _Version extends Notifier<String> {
  @override
  String build() => 'a';

  void announce(String version) => state = version;
}

final _version = NotifierProvider<_Version, String>(_Version.new);

void main() {
  final now = DateTime(2026, 11, 24, 12);

  test('a dead line fetches a subscription not updated lately', () {
    expect(
      vpsShouldRefresh(
        now: now,
        updatedAt: now.subtract(const Duration(hours: 5)),
        triedAt: null,
      ),
      isTrue,
    );
    expect(vpsShouldRefresh(now: now, updatedAt: null, triedAt: null), isTrue);
  });

  test('an update stamped under a clock running ahead is not fresh', () {
    expect(
      vpsShouldRefresh(
        now: now,
        updatedAt: now.add(const Duration(days: 400)),
        triedAt: null,
      ),
      isTrue,
    );
  });

  test('not right after an update, and not again within half an hour', () {
    expect(
      vpsShouldRefresh(
        now: now,
        updatedAt: now.subtract(const Duration(minutes: 3)),
        triedAt: null,
      ),
      isFalse,
    );
    expect(
      vpsShouldRefresh(
        now: now,
        updatedAt: now.subtract(const Duration(hours: 5)),
        triedAt: now.subtract(const Duration(minutes: 10)),
      ),
      isFalse,
    );
    expect(
      vpsShouldRefresh(
        now: now,
        updatedAt: now.subtract(const Duration(hours: 5)),
        triedAt: now.subtract(const Duration(minutes: 31)),
      ),
      isTrue,
    );
  });

  test('a top-up or renewal the subscription has not caught up with', () {
    final expire = DateTime(2026, 12, 31);
    final member = VpsMember(
      name: 'Ann',
      enabled: true,
      quotaGb: 100,
      expireAt: expire,
    );
    final same = SubscriptionInfo(
      total: 100 * (1 << 30),
      expire: expire.millisecondsSinceEpoch ~/ 1000,
    );
    expect(vpsHeaderBehindPanel(same, member), isFalse);
    expect(
      vpsHeaderBehindPanel(same.copyWith(total: 50 * (1 << 30)), member),
      isTrue,
    );
    expect(
      vpsHeaderBehindPanel(
        same.copyWith(expire: same.expire - 30 * 86400),
        member,
      ),
      isTrue,
    );
    const unlimited = VpsMember(name: 'Bo', enabled: true);
    expect(vpsHeaderBehindPanel(const SubscriptionInfo(), unlimited), isFalse);
  });

  test(
    'unlimited and a fully shared allowance are distinct in both directions',
    () {
      const unlimited = VpsMember(name: 'Example', enabled: true);
      final shared = VpsMember.fromJson({'quota_gb': 10, 'quota_eff': 0});
      const cap = SubscriptionInfo(total: 1);
      expect(vpsHeaderBehindPanel(cap, unlimited), isTrue);
      expect(vpsHeaderBehindPanel(const SubscriptionInfo(), shared), isTrue);
      expect(vpsHeaderBehindPanel(cap, shared), isFalse);
      expect(
        vpsHeaderBehindPanel(const SubscriptionInfo(total: 1024), shared),
        isTrue,
      );
      expect(
        vpsHeaderBehindPanel(
          const SubscriptionInfo(total: 1 << 30),
          const VpsMember(name: 'Example', enabled: true, quotaGb: 1.0001),
        ),
        isFalse,
      );
      final huge = VpsMember.fromJson({'quota_gb': 1e308});
      expect(vpsHeaderBehindPanel(cap, huge), isFalse);
      expect(vpsHeaderBehindPanel(cap.copyWith(expire: 3600), huge), isTrue);
    },
  );

  group('version sync', () {
    late _Downloads downloads;
    late ProviderContainer container;

    Future<Profile> start(WidgetTester tester, int id) async {
      SharedPreferences.setMockInitialValues({});
      await preferences.rebind();
      final profile = Profile(
        id: id,
        type: ProfileType.url,
        url: 'https://192.0.2.1/sub',
        autoUpdateDuration: Duration.zero,
      );
      downloads = _Downloads();
      container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          currentProfileIdProvider.overrideWithBuild((_, _) => id),
          profilesActionProvider.overrideWith(() => downloads),
          vpsMemberNowProvider.overrideWith(
            (ref) => AsyncData(
              VpsMemberResult(
                member: VpsMember(
                  name: 'Example',
                  enabled: true,
                  configVersion: ref.watch(_version),
                ),
              ),
            ),
          ),
          vpsConfigVersionSyncProvider.overrideWith(
            (ref) => vpsSynchronizeConfigVersion(
              ref,
              clock: tester.binding.clock.now,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(vpsConfigVersionSyncProvider, (_, _) {});
      await tester.pump(Duration.zero);
      expect(downloads.attempts, hasLength(1));
      return profile;
    }

    testWidgets(
      'record a committed download even after its timestamp changes',
      (tester) async {
        final profile = await start(tester, 21);
        container
            .read(profilesProvider.notifier)
            .put(profile.copyWith(lastUpdateDate: DateTime(2026)));
        await tester.pump(Duration.zero);
        downloads.attempts.single.complete(true);
        await tester.pump(Duration.zero);
        expect(await preferences.getVpsConfigVersion(profile.id), 'a');
        await tester.pump(const Duration(minutes: 3));
        expect(downloads.attempts, hasLength(1));
      },
    );

    testWidgets(
      'a newer version during a download is followed without another poll',
      (tester) async {
        final profile = await start(tester, 22);
        container.read(_version.notifier).announce('b');
        await tester.pump(Duration.zero);
        downloads.attempts.single.complete(true);
        await tester.pump(Duration.zero);
        await tester.pump(const Duration(seconds: 59));
        expect(downloads.attempts, hasLength(1));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(Duration.zero);
        expect(downloads.attempts, hasLength(2));
        downloads.attempts.last.complete(true);
        await tester.pump(Duration.zero);
        expect(await preferences.getVpsConfigVersion(profile.id), 'b');
      },
    );

    testWidgets('an old download cannot acknowledge a changed source', (
      tester,
    ) async {
      final profile = await start(tester, 23);
      container
          .read(profilesProvider.notifier)
          .put(profile.copyWith(url: 'https://192.0.2.2/other'));
      await tester.pump(Duration.zero);
      downloads.attempts.single.complete(true);
      await tester.pump(Duration.zero);
      expect(await preferences.getVpsConfigVersion(profile.id), isNull);
      await tester.pump(const Duration(minutes: 1));
      await tester.pump(Duration.zero);
      expect(downloads.attempts, hasLength(2));
      downloads.attempts.last.complete(true);
      await tester.pump(Duration.zero);
      expect(await preferences.getVpsConfigVersion(profile.id), 'a');
    });

    testWidgets('disabling auto update pauses panel downloads until enabled', (
      tester,
    ) async {
      final profile = await start(tester, 25);
      final owner = container.read(profilesProvider.notifier);
      owner.put(profile.copyWith(autoUpdate: false));
      await tester.pump(Duration.zero);
      downloads.attempts.single.complete(false);
      container.read(_version.notifier).announce('b');
      await tester.pump(const Duration(hours: 1));
      expect(downloads.attempts, hasLength(1));
      expect(await preferences.getVpsConfigVersion(profile.id), isNull);

      owner.put(profile);
      await tester.pump(Duration.zero);
      expect(downloads.attempts, hasLength(2));
      downloads.attempts.last.complete(true);
      await tester.pump(Duration.zero);
      expect(await preferences.getVpsConfigVersion(profile.id), 'b');
    });

    testWidgets('a failed download waits for backoff and then retries', (
      tester,
    ) async {
      final profile = await start(tester, 24);
      downloads.attempts.single.completeError(const SocketException('offline'));
      await tester.pump(Duration.zero);
      await tester.pump(const Duration(seconds: 119));
      expect(downloads.attempts, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(Duration.zero);
      expect(downloads.attempts, hasLength(2));
      downloads.attempts.last.complete(true);
      await tester.pump(Duration.zero);
      expect(await preferences.getVpsConfigVersion(profile.id), 'a');
    });
  });

  group('config_version', () {
    test('the panel field is read only when it looks like one', () {
      expect(
        VpsMember.fromJson({
          'config_version': '0A1b2c3d4e5f6789',
        }).configVersion,
        '0a1b2c3d4e5f6789',
      );
      for (final bad in [null, '', 'not hex', 12, 'f' * 65]) {
        expect(
          VpsMember.fromJson({'config_version': bad}).configVersion,
          isNull,
        );
      }
    });

    test('a new version fetches once and is kept after the fetch', () async {
      String? stored = '1111111111111111';
      var fetched = 0;
      Future<bool> follow(String v) => vpsFollowConfigVersion(
        version: v,
        load: () async => stored,
        save: (value) async => stored = value,
        update: () async {
          fetched++;
          return true;
        },
      );
      expect(await follow('1111111111111111'), isFalse);
      expect(fetched, 0);
      expect(await follow('2222222222222222'), isTrue);
      expect(fetched, 1);
      expect(stored, '2222222222222222');
      expect(await follow('2222222222222222'), isFalse);
      expect(fetched, 1);
    });

    test('a fetch that was not committed acknowledges nothing', () async {
      String? stored = '1111111111111111';
      // deleted or its source changed while downloading
      expect(
        await vpsFollowConfigVersion(
          version: '2222222222222222',
          load: () async => stored,
          save: (value) async => stored = value,
          update: () async => false,
        ),
        isFalse,
      );
      expect(stored, '1111111111111111');
      // committed, but the subscription is another one by now
      expect(
        await vpsFollowConfigVersion(
          version: '2222222222222222',
          load: () async => stored,
          save: (value) async => stored = value,
          update: () async => true,
          stillSame: () => false,
        ),
        isFalse,
      );
      expect(stored, '1111111111111111');
    });

    test('retries back off from a minute to half an hour', () {
      expect(vpsConfigRetryDelay(0), const Duration(minutes: 1));
      expect(vpsConfigRetryDelay(1), const Duration(minutes: 2));
      expect(vpsConfigRetryDelay(4), const Duration(minutes: 16));
      expect(vpsConfigRetryDelay(5), const Duration(minutes: 30));
      expect(vpsConfigRetryDelay(50), const Duration(minutes: 30));
    });

    test(
      'a failed fetch keeps the old version, so it is tried again',
      () async {
        String? stored = '1111111111111111';
        await expectLater(
          vpsFollowConfigVersion(
            version: '2222222222222222',
            load: () async => stored,
            save: (value) async => stored = value,
            update: () async => throw const SocketException('down'),
          ),
          throwsA(isA<SocketException>()),
        );
        expect(stored, '1111111111111111');
      },
    );
  });
}
