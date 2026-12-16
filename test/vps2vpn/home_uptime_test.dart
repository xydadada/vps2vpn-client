import 'dart:convert';

import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/service_status.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:fl_clash/vps2vpn/devices.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:fl_clash/vps2vpn/tun_ready.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _profile = Profile(id: 1, autoUpdateDuration: Duration.zero);

class _Ips extends OutboundIpProbe {
  @override
  RoutedProbeState<String, IpInfo> build() => const RoutedProbeState();
  @override
  void watch(String target) {}
  @override
  void unwatch(String target) {}
}

class _Exit extends _Ips {
  @override
  RoutedProbeState<String, IpInfo> build() => const RoutedProbeState({
    routedOutbound: ProbeEntry(
      phase: ProbePhase.fresh,
      value: IpInfo(ip: '192.0.2.7', countryCode: 'US'),
    ),
  });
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

ProviderContainer _connectionContainer(
  bool started, {
  bool suspended = false,
  Group? selectedGroup,
}) {
  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles([_profile])),
      currentProfileProvider.overrideWithValue(_profile),
      isStartProvider.overrideWithValue(started),
      suspendProvider.overrideWithValue(suspended),
      if (selectedGroup != null)
        groupsProvider.overrideWithBuild((_, _) => [selectedGroup]),
      if (selectedGroup != null)
        currentGroupsStateProvider.overrideWithValue(
          GroupsState(value: [selectedGroup]),
        ),
      outboundIpProbeProvider.overrideWith(_Exit.new),
      serviceStatusProvider.overrideWith(_Services.new),
      vpsRemovedProvider.overrideWith(_Removed.new),
      vpsMemberProvider.overrideWith((ref) async => null),
      localIpProvider.overrideWithValue(null),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  return container;
}

void main() {
  testWidgets('keep the first link when switching navigation layouts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        outboundIpProbeProvider.overrideWith(_Ips.new),
        serviceStatusProvider.overrideWith(_Services.new),
        vpsRemovedProvider.overrideWith(_Removed.new),
        vpsMemberProvider.overrideWith((ref) async => null),
        localIpProvider.overrideWithValue(null),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    final previousTab = vpsTab.value;
    addTearDown(() => vpsTab.value = previousTab);
    vpsTab.value = vpsTabHome;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('en'), child: VpsShell()),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final field = find.byType(EditableText);
    await tester.enterText(field, 'https://example.invalid/sub/partial');
    for (final width in [720.0, 580.0, 364.0, 1080.0]) {
      tester.view.physicalSize = Size(width, width == 364 ? 350 : 720);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        tester.widget<EditableText>(field).controller.text,
        endsWith('/partial'),
      );
      expect(find.text('Import'), findsOneWidget);
      expect(find.text('Speed'), findsNothing);
      if (width == 364) {
        final bottom = tester
            .getBottomRight(find.widgetWithText(VpsButton, 'File'))
            .dy;
        expect(bottom, lessThan(350 - 82));
        expect(find.text('Paste').hitTestable(), findsOneWidget);
        expect(find.text('File').hitTestable(), findsOneWidget);
      }
      expect(
        find.text('Proxy mode'),
        width < 600 ? findsNothing : findsOneWidget,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final language in ['en', 'zh']) {
    testWidgets('one first-use import on a narrow phone ($language)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([])),
          outboundIpProbeProvider.overrideWith(_Ips.new),
          serviceStatusProvider.overrideWith(_Services.new),
          vpsRemovedProvider.overrideWith(_Removed.new),
          vpsMemberProvider.overrideWith((ref) async => null),
          localIpProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      globalState.container = container;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(locale: Locale(language), child: const VpsHomePage()),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final submit = find.text(language == 'en' ? 'Import' : '导入');
      expect(submit, findsOneWidget);
      expect(
        tester.widget<VpsImportField>(find.byType(VpsImportField)).withFile,
        isTrue,
      );
      expect(find.text(language == 'en' ? 'Speed' : '实时速度'), findsNothing);
      expect(find.text(language == 'en' ? 'Proxy mode' : '代理模式'), findsNothing);
      expect(tester.getBottomRight(submit).dy, lessThan(550));
      final field = find.byType(EditableText);
      await tester.enterText(field, 'invalid');
      await tester.tap(submit);
      await tester.pump();
      expect(tester.widget<EditableText>(field).controller.text, 'invalid');
      expect(tester.takeException(), isNull);
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      tester.view.physicalSize = const Size(1080, 720);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(submit, findsOneWidget);
      expect(tester.widget<EditableText>(field).controller.text, 'invalid');
      expect(find.text(language == 'en' ? 'Speed' : '实时速度'), findsNothing);
      tester.view.physicalSize = const Size(320, 640);
      await tester.pump();
      expect(tester.widget<EditableText>(field).controller.text, 'invalid');
      container.read(profilesProvider.notifier).put(_profile);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(VpsImportField), findsNothing);
      expect(find.text(language == 'en' ? 'Connect' : '连接'), findsOneWidget);
      final speed = find.text(language == 'en' ? 'Speed' : '实时速度');
      final mode = find.text(language == 'en' ? 'Proxy mode' : '代理模式');
      expect(speed, findsNothing);
      expect(tester.getBottomRight(mode).dy, lessThan(550));
      container.read(runTimeProvider.notifier).value = 1200;
      await tester.pump();
      expect(speed, findsOneWidget);
      container.read(runTimeProvider.notifier).value = null;
      await tester.pump();
      expect(speed, findsNothing);
      await container.read(profilesProvider.notifier).del(_profile.id);
      await tester.pump();
      expect(submit, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final language in ['zh', 'en']) {
    for (final started in [false, true]) {
      testWidgets('home adapts from desktop to phone ($language, $started)', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(664, 571);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = _connectionContainer(started);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              locale: Locale(language),
              child: const VpsHomePage(),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        final power = find.text(
          language == 'zh'
              ? (started ? '断开' : '连接')
              : (started ? 'Disconnect' : 'Connect'),
        );
        final zh = language == 'zh';
        final rule = find.text(
          started
              ? (zh ? '按当前配置的规则分流' : 'Traffic follows your routing rules.')
              : (zh
                    ? '连接后按当前配置的规则分流'
                    : 'Your routing rules apply once connected.'),
        );
        expect(
          tester.getRect(rule).right,
          lessThan(tester.getRect(power).left),
        );
        expect(power.hitTestable(), findsOneWidget);
        final speed = find.text(zh ? '实时速度' : 'Speed');
        final session = find.text(zh ? '本次流量' : 'This session');
        expect(speed, started ? findsOneWidget : findsNothing);
        expect(session, started ? findsOneWidget : findsNothing);
        final next = started ? session : find.text(zh ? '代理模式' : 'Proxy mode');
        final card = find.ancestor(of: next, matching: find.byType(VpsCard));
        expect(tester.getBottomRight(card).dy, lessThan(571 - 82));
        tester.view.physicalSize = const Size(364, 720);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(tester.getCenter(power).dx, closeTo(182, 0.5));
        expect(
          tester.getTopLeft(rule).dy,
          greaterThan(tester.getBottomRight(power).dy),
        );
        if (language == 'en') {
          tester.view.physicalSize = const Size(332, 350);
          tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          final status = find.text(started ? 'Connected' : 'Not connected');
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: status, matching: find.byType(RichText)),
          );
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(
            tester.getRect(status).right,
            lessThan(tester.getRect(power).left),
          );
          expect(power.hitTestable(), findsOneWidget);
          if (started) {
            final heading = tester.renderObject<RenderParagraph>(
              find.descendant(of: session, matching: find.byType(RichText)),
            );
            expect(heading.didExceedMaxLines, isFalse);
          }
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('a paused session without a line never says connected', (
    tester,
  ) async {
    final container = _connectionContainer(true, suspended: true);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('en'), child: VpsHomePage()),
      ),
    );
    await tester.pump();
    expect(find.text('Paused'), findsOneWidget);
    expect(find.text('Waiting to resume'), findsOneWidget);
    expect(find.text('Connected'), findsNothing);
    expect(find.text('Disconnect').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the selected line keeps its rate before a long name', (
    tester,
  ) async {
    const node = 'US Los Angeles · Premium long subscription line ×5 Hysteria2';
    const group = Group(
      type: GroupType.Selector,
      name: 'ThirdParty',
      now: node,
      all: [Proxy(name: node, type: 'ss')],
    );
    tester.view.physicalSize = const Size(332, 350);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = _connectionContainer(false, selectedGroup: group);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('en'), child: VpsHomePage()),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final name = find.textContaining('×5 · Los Angeles');
    expect(name, findsOneWidget);
    expect(
      tester.getRect(name).right,
      lessThan(tester.getRect(find.text('Connect')).left),
    );
    expect(find.text('Connect').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final started in [false, true]) {
    testWidgets(
      'short window keeps the connection heading above the tabs ($started)',
      (tester) async {
        tester.view.physicalSize = const Size(364, 350);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = _connectionContainer(started);
        final previousTab = vpsTab.value;
        addTearDown(() => vpsTab.value = previousTab);
        vpsTab.value = vpsTabHome;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const TestApp(locale: Locale('en'), child: VpsShell()),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        final title = find.text(started ? 'United States' : 'Ready');
        final power = find.text(started ? 'Disconnect' : 'Connect');
        expect(tester.getBottomRight(title).dy, lessThan(350 - 82));
        expect(tester.getBottomRight(power).dy, lessThan(350 - 82));
        expect(power.hitTestable(), findsOneWidget);
        tester.view.physicalSize = const Size(364, 720);
        await tester.pump();
        expect(
          tester.getCenter(title).dy,
          greaterThan(tester.getBottomRight(power).dy),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('the uptime tick rebuilds the uptime chip, not the hero', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([_profile])),
        currentProfileProvider.overrideWithValue(_profile),
        currentGroupsStateProvider.overrideWithValue(
          const GroupsState(value: []),
        ),
        isStartProvider.overrideWithValue(true),
        outboundIpProbeProvider.overrideWith(_Ips.new),
        serviceStatusProvider.overrideWith(_Services.new),
        vpsRemovedProvider.overrideWith(_Removed.new),
        vpsTunReadyProvider.overrideWith(
          (ref) => Stream.value(VpsTunReadiness.ready),
        ),
        vpsMemberProvider.overrideWith(
          (ref) async => VpsMemberResult(
            member: VpsMember.fromJson(
              jsonDecode(
                    '{"name":"A","enabled":true,"used_up":1024,'
                    '"quota_gb":10,"quota_eff":10}',
                  )
                  as Map<String, Object?>,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    await container.read(vpsMemberProvider.future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          includeNavigatorKey: false,
          locale: Locale('en'),
          child: VpsHomePage(),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final rebuilt = <String>[];
    debugOnRebuildDirtyWidget = (e, _) =>
        rebuilt.add(e.widget.runtimeType.toString());
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    container.read(runTimeProvider.notifier).value = 61000;
    await tester.pump(const Duration(milliseconds: 16));
    debugOnRebuildDirtyWidget = null;
    expect(find.text('Up 00:01:01'), findsOneWidget);
    expect(rebuilt, contains('_UpTimeChip'));
    expect(rebuilt, isNot(contains('_Hero')));
    expect(rebuilt.length, lessThan(12));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
