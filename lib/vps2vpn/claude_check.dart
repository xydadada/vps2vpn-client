// vps2vpn "Claude": whether this computer looks the same to Claude from
// every side. Anthropic does not publish how it judges an account, so this
// only checks that the environment is consistent.

import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/ip_quality.dart';
import 'package:fl_clash/providers/outbound_ip.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/providers/service_status.dart';
import 'package:fl_clash/vps2vpn/check.dart' show statusText;
import 'package:fl_clash/vps2vpn/exit_check.dart';
import 'package:fl_clash/vps2vpn/home.dart' show countryName;
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:fl_clash/vps2vpn/terminal_proxy.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Claude's own hosts, each asked through the rules for the address
/// Cloudflare sees.
const vpsClaudeHosts = ['claude.ai', 'api.anthropic.com'];

/// Where Claude does not serve, so an exit there cannot work.
const _unsupported = {'CN', 'HK', 'MO', 'RU', 'BY', 'IR', 'KP', 'SY', 'CU'};

final vpsClaudeTraceProvider = FutureProvider.autoDispose<Map<String, IpInfo?>>(
  (ref) async {
    if (!vpsWatchRoute(ref)) return const {};
    final link = ref.keepAlive();
    final timer = Timer(const Duration(minutes: 5), link.close);
    ref.onDispose(timer.cancel);
    final core = ref.read(coreHandlerProvider);
    final answers = await Future.wait([
      for (final host in vpsClaudeHosts)
        vpsAskCore(core, routedOutbound, ['https://$host/cdn-cgi/trace']),
    ]);
    return {
      for (final (i, host) in vpsClaudeHosts.indexed) host: _trace(answers[i]),
    };
  },
);

IpInfo? _trace(OutboundIpResult? result) {
  if (result == null || result.error != null) return null;
  try {
    return IpInfo.fromCloudflareTrace(result.body);
  } on FormatException {
    return null;
  }
}

/// The address both Claude hosts saw (an AI line's), else the general exit.
IpInfo? vpsClaudeExit(IpInfo? exit, Map<String, IpInfo?>? traces) {
  final seen = [for (final t in traces?.values ?? const <IpInfo?>[]) ?t];
  if (seen.isEmpty || seen.any((t) => !vpsSameIp(t.ip, seen.first.ip))) {
    return exit;
  }
  return seen.first;
}

/// The rows only this page has: Claude itself, where it is reached from,
/// and the terminal proxy Claude Code uses.
List<VpsFinding> vpsClaudeFindings(
  BuildContext context, {
  required ProbeEntry<ServiceCheck> claude,
  required IpInfo? exit,
  required IpInfo? general,
  required Map<String, IpInfo?>? traces,
  required AsyncValue<VpsTerminalProxyEvidence> terminalProxy,
  required int port,
}) {
  final rows = <VpsFinding>[];
  final status = claude.isLoading ? null : claude.value?.status;
  final unknown =
      status == null ||
      status == ServiceProbeStatus.timeout ||
      status == ServiceProbeStatus.failed;
  rows.add(
    VpsFinding(
      tr(context, 'Claude 能否打开', 'Can Claude open?'),
      statusText(context, claude),
      unknown
          ? VpsFindingLevel.none
          : status == ServiceProbeStatus.available
          ? VpsFindingLevel.good
          : VpsFindingLevel.bad,
      about: VpsFindingAbout.service,
      incomplete: unknown,
      problem: unknown || status == ServiceProbeStatus.available
          ? null
          : tr(context, 'Claude 打不开', 'Claude does not open'),
    ),
  );
  final country = exit?.countryCode.toUpperCase();
  if (country != null) {
    final blocked = _unsupported.contains(country);
    rows.add(
      VpsFinding(
        tr(context, '出口地区', 'Exit region'),
        countryName(context, country),
        blocked ? VpsFindingLevel.bad : VpsFindingLevel.good,
        problem: blocked
            ? tr(
                context,
                '出口地区 Claude 不支持',
                'Claude does not serve the exit region',
              )
            : null,
      ),
    );
  }
  if (traces != null) {
    final seen = [
      for (final t in traces.values)
        if (t != null) t.ip,
    ];
    final split = seen.any((ip) => !vpsSameIp(ip, seen.first));
    // An empty map or a host left out is missing too, never "one exit".
    final missing = vpsClaudeHosts.any((host) => traces[host] == null);
    final apart =
        !split &&
        general != null &&
        seen.isNotEmpty &&
        !vpsSameIp(seen.first, general.ip);
    rows.add(
      VpsFinding(
        tr(context, 'Claude 各域名的出口', 'Exit for Claude\'s hosts'),
        split
            ? tr(context, '网页和 API 出口不同', 'Web and API use different exits')
            : missing
            ? tr(context, '有域名查不到', 'Some hosts did not answer')
            : apart
            ? tr(context, '同一专用出口', 'One dedicated exit')
            : tr(context, '同一出口', 'One exit'),
        split
            ? VpsFindingLevel.bad
            : missing
            ? VpsFindingLevel.warn
            : VpsFindingLevel.good,
        incomplete: missing,
        problem: split
            ? tr(
                context,
                'Claude 网页和 API 走了不同出口',
                'Claude\'s web and API leave from different addresses',
              )
            : null,
      ),
    );
  }
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    final evidence = terminalProxy.isLoading ? null : terminalProxy.value;
    VpsFinding row(String title, VpsProxyEnvironment? source) {
      final kind = source?.assess(port);
      final text = switch (kind) {
        null =>
          terminalProxy.isLoading
              ? tr(context, '正在读取可见配置', 'Reading visible settings')
              : tr(context, '无法读取', 'Could not read'),
        VpsProxyEvidenceKind.absent => tr(
          context,
          '这里未设置代理变量',
          'No proxy variables in this source',
        ),
        VpsProxyEvidenceKind.localAddress => tr(
          context,
          '地址和端口匹配；连接未验证',
          'Address and port match; connection unverified',
        ),
        VpsProxyEvidenceKind.otherAddress => tr(
          context,
          '配置了其他地址或端口',
          'Another address or port is configured',
        ),
        VpsProxyEvidenceKind.uncertain => tr(
          context,
          '配置需核对；协议、认证或绕过规则未验证',
          'Check settings; protocol, authentication or bypass is unverified',
        ),
      };
      return VpsFinding(
        title,
        text,
        kind == VpsProxyEvidenceKind.otherAddress ||
                kind == VpsProxyEvidenceKind.uncertain
            ? VpsFindingLevel.warn
            : VpsFindingLevel.none,
        about: VpsFindingAbout.device,
      );
    }

    if (evidence?.registryAttempted == true || Platform.isWindows) {
      rows.add(
        row(
          tr(context, 'Windows 用户默认代理变量', 'Windows user proxy defaults'),
          evidence?.userDefaults,
        ),
      );
    }
    rows.add(
      row(
        tr(context, '本应用继承的代理变量', 'Proxy variables inherited by this app'),
        evidence?.appEnvironment,
      ),
    );
    rows.add(
      VpsFinding(
        tr(context, '实际终端（Claude Code）', 'Actual terminal (Claude Code)'),
        tr(
          context,
          '无法从这里确认；请在使用它的终端核对',
          'Cannot confirm here; check in the terminal that runs it',
        ),
        VpsFindingLevel.none,
        about: VpsFindingAbout.device,
      ),
    );
  }
  return rows;
}

class VpsClaudePage extends ConsumerStatefulWidget {
  const VpsClaudePage({super.key});

  @override
  ConsumerState<VpsClaudePage> createState() => _VpsClaudePageState();
}

class _VpsClaudePageState extends ConsumerState<VpsClaudePage> {
  late final ServiceStatus _services;
  late final OutboundIpProbe _ip;

  @override
  void initState() {
    super.initState();
    _services = ref.read(serviceStatusProvider.notifier)
      ..watch(ServiceTarget.claude);
    _ip = ref.read(outboundIpProbeProvider.notifier)..watch(routedOutbound);
    ref.invalidate(vpsTerminalProxyEvidenceProvider);
  }

  @override
  void dispose() {
    _services.unwatch(ServiceTarget.claude);
    _ip.unwatch(routedOutbound);
    super.dispose();
  }

  void _recheck() {
    final general = ref.read(outboundIpProbeProvider).valueOf(routedOutbound);
    final traces = ref.read(vpsClaudeTraceProvider);
    if (!traces.isLoading) {
      vpsRetryFailedQuality(
        ref,
        vpsClaudeExit(general, traces.asData?.value)?.ip,
      );
    }
    _ip.refresh([routedOutbound]);
    _services.refresh([ServiceTarget.claude]);
    ref.invalidate(vpsExitFactsProvider);
    ref.invalidate(vpsClaudeTraceProvider);
    ref.invalidate(vpsTerminalProxyEvidenceProvider);
  }

  @override
  Widget build(BuildContext context) {
    final isStart = ref.watch(isStartProvider);
    final narrow =
        MediaQuery.sizeOf(context).width <
        MediaQuery.textScalerOf(context).scale(460);
    final recheck = VpsButton(
      label: tr(context, '重新检测', 'Check again'),
      icon: VpsIcon.refresh,
      onTap: _recheck,
    );
    return VpsPage(
      title: tr(context, 'Claude 环境检查', 'Claude environment'),
      subtitle: tr(
        context,
        '只检查环境是否一致；Anthropic 未公开其判断规则',
        'Checks only that things agree; Anthropic does not publish its rules',
      ),
      action: narrow || !isStart ? null : recheck,
      children: [
        if (narrow && isStart) ...[
          Align(alignment: Alignment.centerLeft, child: recheck),
          const SizedBox(height: 12),
        ],
        if (!isStart)
          VpsEmptyCard(
            icon: VpsIcon.sparkle,
            title: tr(context, '请先连接，再进行检测', 'Connect first, then check'),
            text: tr(
              context,
              '连接后检查能否打开、地区和出口是否正常',
              'Once connected, this checks that Claude opens, serves your exit '
                  'region and sees one exit for all its hosts',
            ),
            action: VpsButton(
              label: tr(context, '去连接', 'Go to Overview'),
              icon: VpsIcon.power,
              filled: true,
              onTap: () => vpsTab.value = vpsTabHome,
            ),
          )
        else
          _report(context),
      ],
    );
  }

  Widget _report(BuildContext context) {
    final entry = ref.watch(
      outboundIpProbeProvider.select((s) => s.entryOf(routedOutbound)),
    );
    final general = entry.phase == ProbePhase.fresh ? entry.value : null;
    final claude = ref.watch(
      serviceStatusProvider.select((s) => s.entryOf(ServiceTarget.claude)),
    );
    final traces = ref.watch(vpsClaudeTraceProvider);
    final facts = ref.watch(vpsExitFactsProvider);
    final terminal = ref.watch(vpsTerminalProxyEvidenceProvider);
    final answers = traces.isLoading
        ? null
        : traces.asData?.value ?? const <String, IpInfo?>{};
    final exit = vpsClaudeExit(general, answers);
    final ip = exit?.ip;
    final quality = ip == null ? null : ref.watch(ipQualityProvider(ip));
    final port = ref.watch(patchClashConfigProvider.select((s) => s.mixedPort));
    final found = [
      ...vpsClaudeFindings(
        context,
        claude: claude,
        exit: exit,
        general: general,
        traces: answers,
        terminalProxy: terminal,
        port: port,
      ),
      ...vpsExitFindings(
        context,
        exit: exit,
        quality: quality?.asData?.value,
        qualityFailed: quality?.hasError ?? false,
        facts: facts.isLoading
            ? null
            : facts.asData?.value ?? const VpsExitFacts(),
        offset: DateTime.now().timeZoneOffset,
        localeName: Platform.localeName,
      ),
    ];
    final rows = [
      for (final about in VpsFindingAbout.values)
        ...found.where((r) => r.about == about),
    ];
    final settled =
        !entry.isLoading &&
        entry.phase != ProbePhase.empty &&
        !traces.isLoading &&
        !facts.isLoading &&
        !terminal.isLoading &&
        quality?.isLoading != true &&
        !claude.isLoading &&
        claude.phase != ProbePhase.empty;
    return VpsFindingCard(
      rows: rows,
      settled: settled,
      copyText: () => [
        vpsExitVerdict(context, rows),
        if (exit != null)
          '${tr(context, '出口', 'Exit')}: ${countryName(context, exit.countryCode)} ${vpsMaskLast(exit.ip)}',
        for (final r in rows) '${r.title}: ${r.value}',
      ].join('\n'),
    );
  }
}
