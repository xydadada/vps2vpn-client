import 'dart:async';

import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/service_status.dart';
import 'package:fl_clash/vps2vpn/check.dart';
import 'package:fl_clash/vps2vpn/claude_check.dart';
import 'package:fl_clash/vps2vpn/exit_check.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/terminal_proxy.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_app.dart';

const _address = '2001:db8:1234:5678:1234:5678:1234:5678';
const _ip = IpInfo(ip: _address, countryCode: 'US');
const _geo = 'United States - Example Broadband Communications Company';
const _facts = VpsExitFacts(
  hasGlobalIpv6: false,
  dns: (ip: '192.0.2.53', geo: _geo),
);

class _Ips extends OutboundIpProbe {
  _Ips(this.initial);
  final ProbeEntry<IpInfo> initial;
  @override
  RoutedProbeState<String, IpInfo> build() =>
      RoutedProbeState({routedOutbound: initial});
  @override
  void watch(String target) {}
  @override
  void unwatch(String target) {}
  @override
  void refresh(Iterable<String> targets) {}
  void replace(IpInfo ip) => state = RoutedProbeState({
    routedOutbound: ProbeEntry(phase: ProbePhase.fresh, value: ip),
  });
}

class _Services extends ServiceStatus {
  @override
  RoutedProbeState<ServiceTarget, ServiceCheck> build() =>
      const RoutedProbeState({
        ServiceTarget.claude: ProbeEntry(phase: ProbePhase.failed),
        ServiceTarget.chatgpt: ProbeEntry(
          phase: ProbePhase.probing,
          value: ServiceCheck(ServiceProbeStatus.available, region: 'JP'),
        ),
        ServiceTarget.gemini: ProbeEntry(
          phase: ProbePhase.fresh,
          value: ServiceCheck(ServiceProbeStatus.disallowedIsp, region: 'US'),
        ),
      });
  @override
  void watch(ServiceTarget target) {}
  @override
  void unwatch(ServiceTarget target) {}
  @override
  void refresh(Iterable<ServiceTarget> targets) {}
}

Future<_Ips> _page(
  WidgetTester tester, {
  bool failed = false,
  bool claude = false,
  double width = 640,
  double scale = 1,
  Future<IpQuality> Function()? quality,
}) async {
  SharedPreferences.setMockInitialValues({});
  await preferences.rebind();
  tester.view.physicalSize = Size(width, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final ips = _Ips(
    failed
        ? const ProbeEntry(phase: ProbePhase.failed)
        : const ProbeEntry(phase: ProbePhase.fresh, value: _ip),
  );
  await tester.pumpWidget(
    TestApp(
      includeNavigatorKey: false,
      locale: const Locale('en'),
      overrides: [
        isStartProvider.overrideWithValue(true),
        currentProfileProvider.overrideWithValue(null),
        vpsMainGroupProvider.overrideWithValue(null),
        vpsMemberNowProvider.overrideWithValue(const AsyncData(null)),
        outboundIpProbeProvider.overrideWith(() => ips),
        serviceStatusProvider.overrideWith(_Services.new),
        vpsExitFactsProvider.overrideWith((_) async => _facts),
        vpsClaudeTraceProvider.overrideWith((_) async => const {}),
        vpsTerminalProxyEvidenceProvider.overrideWith(
          (_) async => VpsTerminalProxyEvidence(
            appEnvironment: VpsProxyEnvironment({}),
            registryAttempted: false,
          ),
        ),
        ipQualityProvider.overrideWith(
          (_, ip) async =>
              quality?.call() ??
              Future.value(
                IpQuality(
                  ip: ip,
                  source: IpQualitySource.identMe,
                  type: IpType.residential,
                ),
              ),
        ),
      ],
      child: claude ? const VpsClaudePage() : const VpsCheckPage(),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return ips;
}

void main() {
  for (final claude in [false, true]) {
    testWidgets(
      'a failed lookup finishes with a copyable partial report (Claude: $claude)',
      (tester) async {
        await _page(tester, failed: true, claude: claude);
        expect(find.text('Checks incomplete'), findsOneWidget);
        expect(find.text('All good'), findsNothing);
        final copy = find.widgetWithText(VpsButton, 'Copy results');
        expect(tester.widget<VpsButton>(copy).onTap, isNotNull);
        expect(find.text('Check failed'), findsWidgets);
        expect(find.text('Claude does not open'), findsNothing);
      },
    );
  }
  testWidgets('rechecking a service excludes the old result and region', (
    tester,
  ) async {
    await _page(tester);
    expect(find.text('0 / 11'), findsOneWidget);
    expect(find.text('JP'), findsNothing);
    expect(find.text('Available'), findsNothing);
  });
  testWidgets('quality stays pending until its answer arrives', (tester) async {
    final answer = Completer<IpQuality>();
    var calls = 0;
    await _page(
      tester,
      quality: () async {
        if (++calls == 1) return answer.future;
        return const IpQuality(
          ip: _address,
          source: IpQualitySource.identMe,
          type: IpType.residential,
        );
      },
    );
    final copy = find.widgetWithText(VpsButton, 'Copy results');
    expect(tester.widget<VpsButton>(copy).onTap, isNull);
    answer.completeError(StateError('unavailable'));
    await tester.pump();
    await tester.pump();
    expect(tester.widget<VpsButton>(copy).onTap, isNotNull);
    expect(find.text('Checks incomplete'), findsOneWidget);
    await tester.tap(find.text('Recheck'));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(find.text('Home broadband IP'), findsOneWidget);
    expect(find.text('All good'), findsOneWidget);
  });
  testWidgets(
    'long results wrap at 150% and changing the exit hides the address',
    (tester) async {
      final ips = await _page(tester, width: 320, scale: 1.5);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Show'));
      await tester.tap(find.text('Show'));
      await tester.pump();
      expect(find.text(_address), findsOneWidget);
      for (final text in [_address, _geo, 'Datacenter IP blocked']) {
        final rich = find.descendant(
          of: find.text(text),
          matching: find.byType(RichText),
        );
        expect(
          tester.renderObject<RenderParagraph>(rich).didExceedMaxLines,
          isFalse,
        );
      }
      expect(tester.takeException(), isNull);
      ips.replace(const IpInfo(ip: '198.51.100.4', countryCode: 'JP'));
      await tester.pump();
      expect(find.text('198.51.100.4'), findsNothing);
      expect(find.text('Show'), findsOneWidget);
    },
  );
}
