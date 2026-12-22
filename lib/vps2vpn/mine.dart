// vps2vpn "Me": your subscriptions, look and language, and the door to
// advanced mode.

import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/account.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:fl_clash/vps2vpn/devices.dart';
import 'package:fl_clash/vps2vpn/feedback.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart' show vpsMemberNowProvider;
import 'package:fl_clash/vps2vpn/profile_health.dart';
import 'package:fl_clash/vps2vpn/qr_view.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:fl_clash/vps2vpn/subscription_notice.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart' show BannerLevel, ThemeMode, Tooltip;

/// vps2vpn: strict-route is on by default for the Windows TUN (see
/// withWindowsStrictRoute in lib/common/migration.dart). This switch turns it
/// off for VMs and LAN setups it breaks, keeping the key so the choice sticks.
/// The TUN override page shows the same key in advanced mode.
class _LanCompatibilityRow extends ConsumerWidget {
  const _LanCompatibilityRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strictRoute = ref.watch(
      patchClashConfigProvider.select(
        (state) =>
            state.tunOverrideKeys.contains(TunOverrideKey.strictRoute) &&
            state.tunOverride.strictRoute,
      ),
    );
    return VpsRow(
      icon: VpsIcon.network,
      title: tr(context, '局域网兼容模式', 'LAN compatibility mode'),
      subtitle: tr(
        context,
        '虚拟机或局域网里的打印机、NAS 无法连接时打开',
        'Turn on when VMs or printers and NAS on your network stop working',
      ),
      info: tr(
        context,
        '使用虚拟网卡时，如果虚拟机（VirtualBox、Hyper-V）或局域网中的打印机、NAS 无法连接，请打开此项。打开后，少量请求（域名查询、IPv6）可能不经过你的服务器。',
        'Turn on if, with the virtual adapter, VMs (VirtualBox, Hyper-V) or '
            'printers and NAS on your network stop working. Some lookups and '
            'IPv6 traffic may then skip your server.',
      ),
      trailing: VpsSwitch(
        value: !strictRoute,
        // A setup-only change: CoreManager's setupPatch listener re-applies.
        onChanged: (compatible) => ref
            .read(patchClashConfigProvider.notifier)
            .update(
              (state) => state.copyWith(
                tunOverride: state.tunOverride.copyWith(
                  strictRoute: !compatible,
                ),
                tunOverrideKeys: {
                  ...state.tunOverrideKeys,
                  TunOverrideKey.strictRoute,
                },
              ),
            ),
      ),
    );
  }
}

class VpsMePage extends ConsumerStatefulWidget {
  const VpsMePage({super.key});

  @override
  ConsumerState<VpsMePage> createState() => _VpsMePageState();
}

class _VpsMePageState extends ConsumerState<VpsMePage> {
  bool _updating = false;

  // Every tap ends in a sentence: what changed, nothing changed, or why not.
  Future<void> _updateProfiles(List<Profile> profiles) async {
    if (_updating) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final action = container.read(profilesActionProvider.notifier);
    setState(() => _updating = true);
    final results = <(String, VpsProfileHealth)>[];
    try {
      for (final profile in profiles) {
        final current = container.read(profilesProvider).getProfile(profile.id);
        if (current == null || current.type != ProfileType.url) continue;
        try {
          await action.updateProfile(current, showLoading: true);
        } catch (_) {}
        final health = container.read(vpsProfileHealthProvider)[current.id];
        if (health != null) results.add((current.realLabel, health));
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
    if (!mounted || results.isEmpty) return;
    dialogs.showBanner(
      [for (final (label, h) in results) vpsUpdateResultText(context, label, h)]
          .join('\n'),
      level: results.any((r) => !r.$2.ok)
          ? BannerLevel.warning
          : BannerLevel.info,
    );
  }

  Future<String?> _replaceLink(Profile profile, String link) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final failure = await vpsReplaceProfileLink(container, profile, link);
    if (failure != null) return failure;
    final health = container.read(vpsProfileHealthProvider)[profile.id];
    if (mounted && health != null && health.ok) {
      dialogs.showBanner(
        vpsUpdateResultText(context, profile.realLabel, health),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final profiles = ref.watch(profilesProvider);
    final remoteProfiles = profiles
        .where((p) => p.type == ProfileType.url)
        .length;
    final currentId = ref.watch(currentProfileIdProvider);
    final themeMode = ref.watch(
      themeSettingProvider.select((s) => s.themeMode),
    );
    final locale = ref.watch(appSettingProvider.select((s) => s.locale));
    final autoLaunch = ref.watch(
      appSettingProvider.select((s) => s.autoLaunch),
    );
    final advanced = ref.watch(
      appSettingProvider.select((s) => s.advancedMode),
    );
    final smart = ref.watch(appSettingProvider.select((s) => s.smartLines));
    final compact = VpsImportField.compactLayout(context);

    return VpsPage(
      title: tr(context, '设置', 'Settings'),
      subtitle: compact
          ? null
          : tr(
              context,
              '订阅、连接、外观和更新',
              'Subscription, connection, look and updates',
            ),
      children: [
        if (!compact || profiles.isNotEmpty)
          VpsSectionTitle(
            tr(context, '订阅', 'Subscriptions'),
            // One subscription has its own refresh on its card.
            trailing: remoteProfiles < 2
                ? null
                : VpsPressable(
                    onTap: _updating ? null : () => _updateProfiles(profiles),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        VpsIconView(VpsIcon.refresh, size: 15, color: p.accent),
                        const SizedBox(width: 5),
                        Text(
                          _updating
                              ? context.appLocalizations.loading
                              : tr(context, '全部更新', 'Update all'),
                          style: vpsText(
                            p,
                            size: 13,
                            weight: FontWeight.w600,
                            color: p.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        const VpsAccountCard(),
        for (final profile in profiles)
          Padding(
            key: ValueKey(profile.id),
            padding: const EdgeInsets.only(bottom: 12),
            child: _ProfileCard(
              profile: profile,
              selected: profile.id == currentId,
              onTap: () => ref.read(currentProfileIdProvider.notifier).value =
                  profile.id,
              onUpdate: _updating ? null : () => _updateProfiles([profile]),
              onReplace: (link) => _replaceLink(profile, link),
            ),
          ),
        const VpsDevicesRow(),
        VpsCard(
          highlight: profiles.isEmpty,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                profiles.isEmpty
                    ? tr(context, '导入订阅', 'Import a subscription')
                    : tr(context, '导入更多订阅', 'Import another'),
                style: vpsText(p, size: 14.5, weight: FontWeight.w600),
              ),
              if (!compact) ...[
                const SizedBox(height: 4),
                Text(
                  tr(
                    context,
                    '粘贴或输入订阅链接后点击「导入」，也可以导入本地配置文件',
                    'Paste or type the link, then ${vpsClick()} "Import"; or import '
                        'a local config file',
                  ),
                  style: vpsText(p, size: 13, color: p.soft),
                ),
              ],
              const SizedBox(height: 14),
              // Added: the next step is connecting, which lives on Home.
              VpsImportField(
                withFile: true,
                onAdded: () => vpsTab.value = vpsTabHome,
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        VpsSectionTitle(tr(context, '连接', 'Connection')),
        VpsCard(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          child: Column(
            children: [
              VpsRow(
                icon: VpsIcon.bolt,
                title: tr(context, '智能线路', 'Smart line'),
                subtitle: tr(
                  context,
                  '在一台服务器内自动用最快的节点，整台不通才换服务器，出口 IP 保持稳定；AI 服务使用固定出口',
                  'Uses the fastest node of a server and changes server only '
                      'when it stops answering, so the exit IP stays steady; '
                      'AI services use a fixed exit',
                ),
                trailing: VpsSwitch(
                  value: smart,
                  onChanged: (v) {
                    ref
                        .read(appSettingProvider.notifier)
                        .update((s) => s.copyWith(smartLines: v));
                    // The groups are built when the profile is applied.
                    ref
                        .read(setupActionProvider.notifier)
                        .applyProfileDebounce(force: true);
                  },
                ),
              ),
              if (smart) ...[
                Container(height: 1, color: p.line),
                VpsRow(
                  icon: VpsIcon.gauge,
                  title: tr(
                    context,
                    '智能线路可使用高倍率节点',
                    'Smart line may use higher-rate nodes',
                  ),
                  subtitle: tr(
                    context,
                    '默认只从 1 倍及以下的节点中选择，都无法连接时才使用高倍率节点；打开后高倍率节点也按顺序使用，可能消耗更多流量',
                    'Off: picks only nodes billed at 1× or less, and '
                        'higher-rate ones only when none answers. On: '
                        'higher-rate nodes take their turn too, which may use '
                        'more data',
                  ),
                  trailing: VpsSwitch(
                    value: ref.watch(
                      appSettingProvider.select((s) => s.smartHighRate),
                    ),
                    onChanged: (v) {
                      ref
                          .read(appSettingProvider.notifier)
                          .update((s) => s.copyWith(smartHighRate: v));
                      ref
                          .read(setupActionProvider.notifier)
                          .applyProfileDebounce(force: true);
                    },
                  ),
                ),
              ],
              if (system.isDesktop) ...[
                Container(height: 1, color: p.line),
                VpsRow(
                  icon: VpsIcon.shield,
                  title: tr(context, '连接时自动接管', 'Take over on Connect'),
                  subtitle: tr(
                    context,
                    '自动关闭其他代理软件、避开被占用的端口、清理失效的系统代理',
                    'Close other proxy apps, avoid taken ports, clear stale proxies',
                  ),
                  trailing: VpsSwitch(
                    value: ref.watch(
                      appSettingProvider.select((s) => s.takeover),
                    ),
                    onChanged: (v) {
                      unawaited(preferences.setVpsTakeoverAsked(true));
                      ref
                          .read(appSettingProvider.notifier)
                          .update((s) => s.copyWith(takeover: v));
                    },
                  ),
                ),
                if (system.isWindows) ...[
                  Container(height: 1, color: p.line),
                  const _LanCompatibilityRow(),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: 24),
        VpsSectionTitle(
          system.isDesktop
              ? tr(context, '局域网和终端', 'LAN and terminal')
              : tr(context, '局域网', 'LAN'),
        ),
        const _ShareTools(),
        const SizedBox(height: 24),
        if (system.isDesktop) ...[
          VpsSectionTitle(tr(context, '启动与后台', 'Startup and background')),
          VpsCard(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
            child: Column(
              children: [
                VpsRow(
                  icon: VpsIcon.power,
                  title: tr(context, '开机自启', 'Launch at startup'),
                  trailing: VpsSwitch(
                    value: autoLaunch,
                    onChanged: (v) => ref
                        .read(appSettingProvider.notifier)
                        .update((s) => s.copyWith(autoLaunch: v)),
                  ),
                ),
                Container(height: 1, color: p.line),
                VpsRow(
                  icon: VpsIcon.tray,
                  title: tr(context, '关闭窗口时留在托盘', 'Keep running in tray'),
                  subtitle: tr(
                    context,
                    '点击 × 只隐藏窗口，连接不中断',
                    'Closing the window keeps the connection',
                  ),
                  trailing: VpsSwitch(
                    value: ref.watch(
                      appSettingProvider.select((s) => s.minimizeOnExit),
                    ),
                    onChanged: (v) => ref
                        .read(appSettingProvider.notifier)
                        .update((s) => s.copyWith(minimizeOnExit: v)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
        ],
        VpsSectionTitle(tr(context, '外观和语言', 'Appearance and language')),
        VpsCard(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          child: Column(
            children: [
              _ChoiceRow(
                icon: VpsIcon.sun,
                label: tr(context, '主题', 'Theme'),
                child: VpsSegmented<ThemeMode>(
                  items: const [
                    ThemeMode.system,
                    ThemeMode.light,
                    ThemeMode.dark,
                  ],
                  value: themeMode,
                  labelOf: (m) => switch (m) {
                    ThemeMode.system => tr(context, '跟随系统', 'System'),
                    ThemeMode.light => tr(context, '浅色', 'Light'),
                    ThemeMode.dark => tr(context, '深色', 'Dark'),
                  },
                  onChanged: (m) => ref
                      .read(themeSettingProvider.notifier)
                      .update((s) => s.copyWith(themeMode: m)),
                ),
              ),
              Container(height: 1, color: p.line),
              _ChoiceRow(
                icon: VpsIcon.sparkle,
                label: tr(context, '主题色', 'Accent color'),
                child: const VpsAccentPicker(),
              ),
              Container(height: 1, color: p.line),
              _ChoiceRow(
                icon: VpsIcon.globe,
                label: tr(context, '语言', 'Language'),
                child: VpsSegmented<String?>(
                  items: const [null, 'zh', 'en'],
                  value: locale == null
                      ? null
                      : (locale.startsWith('zh')
                            ? 'zh'
                            : (locale.startsWith('en') ? 'en' : null)),
                  labelOf: (l) => switch (l) {
                    'zh' => '中文',
                    'en' => 'English',
                    _ => tr(context, '跟随系统', 'System'),
                  },
                  onChanged: (l) => ref
                      .read(appSettingProvider.notifier)
                      .update((s) => s.copyWith(locale: l)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        VpsSectionTitle(tr(context, '高级', 'Advanced')),
        VpsCard(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          child: VpsRow(
            icon: VpsIcon.gear,
            title: tr(context, '高级模式', 'Advanced mode'),
            subtitle: tr(
              context,
              '显示全部页面和专业设置',
              'Show every page and expert setting',
            ),
            trailing: VpsSwitch(
              value: advanced,
              onChanged: (v) {
                vps2vpnAdvancedMode = v;
                ref
                    .read(appSettingProvider.notifier)
                    .update((s) => s.copyWith(advancedMode: v));
              },
            ),
          ),
        ),
        const SizedBox(height: 24),
        VpsSectionTitle(tr(context, '关于和帮助', 'About and help')),
        VpsCard(
          child: Row(
            children: [
              const VpsLogo(size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: 'vps2vpn',
                        children: [
                          if (_version() case final v?)
                            TextSpan(
                              text: ' $v',
                              style: vpsText(p, size: 15, color: p.soft),
                            ),
                        ],
                      ),
                      style: vpsText(p, size: 15, weight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      tr(context, '你的私有网络客户端', 'Your private network client'),
                      style: vpsText(p, size: 12.5, color: p.soft),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const VpsUpdateCard(),
        const VpsCard(
          padding: EdgeInsets.symmetric(horizontal: 20, vertical: 6),
          child: VpsFeedbackRow(),
        ),
        const _LegalLine(),
      ],
    );
  }
}

String? _version() {
  try {
    return globalState.packageInfo.version;
  } catch (_) {
    return null;
  }
}

/// The licence notice the GPL asks for, kept out of the way: one faint line
/// at the very bottom of Settings that opens on tap.
class _LegalLine extends StatefulWidget {
  const _LegalLine();

  @override
  State<_LegalLine> createState() => _LegalLineState();
}

class _LegalLineState extends State<_LegalLine> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final style = vpsText(p, size: 11, color: p.muted, height: 1.6);
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Column(
        children: [
          VpsPressable(
            onTap: () => setState(() => _open = !_open),
            child: Text(tr(context, '许可信息', 'Licenses'), style: style),
          ),
          AnimatedSize(
            duration: vpsTime(context, VpsMotion.medium),
            alignment: Alignment.topCenter,
            child: _open
                ? Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      tr(
                        context,
                        'vps2vpn 包含按 GPL-3.0 许可的开源组件（FlClash、mihomo），以及按 OFL 许可的字体（Inter、Noto Sans SC）。'
                            '全部许可文本位于安装目录 data/legal，可向发布方索取对应源代码。',
                        'Includes GPL-3.0 components (FlClash, mihomo) and OFL fonts '
                            '(Inter, Noto Sans SC). All licenses are in data/legal; '
                            'request the source from the publisher.',
                      ),
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

/// Letting other devices and the terminal use the line.
class _ShareTools extends ConsumerStatefulWidget {
  const _ShareTools();

  @override
  ConsumerState<_ShareTools> createState() => _ShareToolsState();
}

class _ShareToolsState extends ConsumerState<_ShareTools> {
  String? _copied;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String key, String text) async {
    if (ref
        .read(networkSettingProvider)
        .authentication
        .credentials
        .isNotEmpty) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = key);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _copied == key) setState(() => _copied = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final allowLan = ref.watch(
      patchClashConfigProvider.select((s) => s.allowLan),
    );
    final port = ref.watch(patchClashConfigProvider.select((s) => s.mixedPort));
    final localIp = ref.watch(localIpProvider);
    final needsAuthentication = ref.watch(
      networkSettingProvider.select(
        (s) => s.authentication.credentials.isNotEmpty,
      ),
    );
    final proxy = 'http://127.0.0.1:$port';
    final commands = <(String, String)>[
      (
        'PowerShell',
        '\$env:HTTP_PROXY="$proxy"; \$env:HTTPS_PROXY="$proxy"; \$env:ALL_PROXY="$proxy"',
      ),
      (
        'CMD',
        'set "HTTP_PROXY=$proxy" && set "HTTPS_PROXY=$proxy" && set "ALL_PROXY=$proxy"',
      ),
      (
        'Bash',
        'export http_proxy=$proxy https_proxy=$proxy all_proxy=$proxy HTTP_PROXY=$proxy HTTPS_PROXY=$proxy ALL_PROXY=$proxy',
      ),
    ];
    final lanAddress = localIp == null || localIp.isEmpty
        ? null
        : '$localIp:$port';
    return VpsCard(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      child: Column(
        children: [
          VpsRow(
            icon: VpsIcon.wifi,
            title: tr(context, '局域网共享', 'Share on LAN'),
            subtitle: allowLan && lanAddress != null
                ? tr(
                    context,
                    '同一网络的设备填写代理 $lanAddress',
                    'Other devices use proxy $lanAddress',
                  )
                : tr(
                    context,
                    '让同一 Wi-Fi 下的手机、电视等设备也走你的线路',
                    'Let phones and TVs on your Wi-Fi use this line',
                  ),
            trailing: VpsSwitch(
              value: allowLan,
              onChanged: (v) => ref
                  .read(patchClashConfigProvider.notifier)
                  .update((s) => s.copyWith(allowLan: v)),
            ),
          ),
          if (system.isDesktop) ...[
            Container(height: 1, color: p.line),
            VpsRow(
              icon: VpsIcon.file,
              title: tr(context, '终端代理', 'Terminal proxy'),
              subtitle: needsAuthentication
                  ? tr(
                      context,
                      '代理已开启认证，请在所用终端工具中单独配置凭据。快捷命令不含认证信息，暂不可复制。',
                      'Proxy authentication is enabled. Configure credentials in your terminal tool; these quick commands contain no credentials and cannot be copied.',
                    )
                  : tr(
                      context,
                      '复制命令到终端，让 git、npm、pip 等也走代理（本窗口有效）',
                      'Paste into a terminal so git, npm, pip use the proxy (this window only)',
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 0, 0, 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (name, cmd) in commands)
                      VpsButton(
                        label: _copied == name
                            ? tr(context, '已复制', 'Copied')
                            : name,
                        icon: VpsIcon.paste,
                        onTap: needsAuthentication
                            ? null
                            : () => _copy(name, cmd),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A labelled choice: label on the left, segmented control on the right.
/// The theme colours offered, coral first; null follows the system accent.
const vpsThemeColors = <(int?, String, String)>[
  (defaultPrimaryColor, '珊瑚', 'Coral'),
  (0xFF0A84FF, '天蓝', 'Blue'),
  (0xFF5E5CE6, '靛蓝', 'Indigo'),
  (0xFFAF52DE, '紫罗兰', 'Violet'),
  (0xFFFF375F, '玫红', 'Rose'),
  (0xFF0FB5AE, '青绿', 'Teal'),
  (null, '跟随系统强调色', 'System accent'),
];

const _rainbow = SweepGradient(
  colors: [
    Color(0xFFFF453A),
    Color(0xFFFFD60A),
    Color(0xFF32D74B),
    Color(0xFF64D2FF),
    Color(0xFF5E5CE6),
    Color(0xFFFF375F),
    Color(0xFFFF453A),
  ],
);

class VpsAccentPicker extends ConsumerWidget {
  const VpsAccentPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = VpsPalette.of(context);
    final current = ref.watch(
      themeSettingProvider.select((s) => s.primaryColor),
    );
    final system = ref.watch(dynamicColorProvider).accentColor;
    return Wrap(
      children: [
        for (final (value, zh, en) in vpsThemeColors)
          VpsPressable(
            semanticLabel: tr(context, zh, en),
            selected: value == current,
            radius: VpsRadius.pill,
            onTap: () => ref
                .read(themeSettingProvider.notifier)
                .update((s) => s.copyWith(primaryColor: value)),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: AnimatedContainer(
                duration: vpsTime(context, VpsMotion.medium),
                curve: VpsMotion.settle,
                width: 30,
                height: 30,
                padding: const EdgeInsets.all(3),
                decoration: ShapeDecoration(
                  shape: CircleBorder(
                    side: BorderSide(
                      color: value == current
                          ? p.text
                          : const Color(0x00000000),
                      width: 2,
                    ),
                  ),
                ),
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: value == null ? null : Color(value),
                    gradient: value == null ? _rainbow : null,
                    shape: const CircleBorder(),
                  ),
                  child: value == null
                      ? Center(
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: ShapeDecoration(
                              color: system,
                              shape: CircleBorder(
                                side: BorderSide(color: p.card, width: 1.5),
                              ),
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.icon,
    required this.label,
    required this.child,
  });

  final VpsIcon icon;
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final head = Row(
      children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: p.track,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VpsRadius.small),
              side: BorderSide(color: p.line),
            ),
          ),
          child: VpsIconView(icon, size: 17, color: p.soft),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: vpsText(p, size: 14.5, weight: FontWeight.w500),
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      // Narrow windows put the choices under the label, full width.
      child: LayoutBuilder(
        builder: (context, c) => c.maxWidth < 480
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [head, const SizedBox(height: 10), child],
              )
            : Row(
                children: [
                  Expanded(child: head),
                  SizedBox(
                    width: 300,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: child,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _ProfileCard extends ConsumerStatefulWidget {
  const _ProfileCard({
    required this.profile,
    required this.selected,
    required this.onTap,
    required this.onUpdate,
    required this.onReplace,
  });

  final Profile profile;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onUpdate;
  final Future<String?> Function(String link) onReplace;

  @override
  ConsumerState<_ProfileCard> createState() => _ProfileCardState();
}

class _ProfileCardState extends ConsumerState<_ProfileCard> {
  bool _replacing = false;
  bool _qr = false;

  @override
  void didUpdateWidget(_ProfileCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.profile;
    final current = widget.profile;
    if (before.url != current.url ||
        before.ageSecretKey != current.ageSecretKey) {
      _replacing = false;
    }
  }

  void _closeReplacement() => setState(() => _replacing = false);

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final selected = widget.selected;
    final onTap = widget.onTap;
    final onUpdate = widget.onUpdate;
    final p = VpsPalette.of(context);
    final busy = ref.watch(
      updatingKeysProvider.select((k) => k.contains(profile.updatingKey)),
    );
    final health = ref.watch(
      vpsProfileHealthProvider.select((m) => m[profile.id]),
    );
    final failing = busy || _replacing ? null : vpsFailingText(context, health);
    // The panel no longer takes this link: the new one replaces it here
    // rather than being imported beside it, even before an update failed.
    final linkChanged =
        ref.watch(vpsMemberNowProvider.select((s) => s.value?.linkChanged)) ==
            true &&
        selected;
    final sub = profile.subscriptionInfo;
    final used = sub?.used ?? 0.0;
    final total = sub?.total ?? 0;
    final ratio = sub?.usage ?? 0.0;
    String? expire;
    final d = sub?.expireDate;
    if (d != null) {
      expire = tr(
        context,
        '${vpsDateText(context, d)}到期',
        'Expires ${vpsDateText(context, d)}',
      );
    }
    final updated = profile.lastUpdateDate;
    return VpsCard(
      onTap: onTap,
      selected: selected,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: vpsTime(context, VpsMotion.medium),
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: selected ? p.accentWash : p.track,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(VpsRadius.small),
                    side: BorderSide(
                      color: selected ? const Color(0x00000000) : p.line,
                    ),
                  ),
                ),
                child: VpsIconView(
                  VpsIcon.servers,
                  size: 17,
                  color: selected ? p.accent : p.soft,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.realLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: vpsText(p, size: 14.5, weight: FontWeight.w600),
                    ),
                    // Only "in use" takes the accent; the rest is a note,
                    // and in the accent it read like an error (#398).
                    Text.rich(
                      TextSpan(
                        children: [
                          if (selected)
                            TextSpan(
                              text: tr(context, '使用中', 'In use'),
                              style: TextStyle(color: p.accent),
                            ),
                          TextSpan(
                            text: [
                              if (selected) '',
                              if (busy)
                                tr(context, '正在更新…', 'Updating…')
                              else if (updated != null)
                                tr(
                                  context,
                                  '上次更新：${_ago(context, updated)}',
                                  'Updated ${_ago(context, updated)}',
                                ),
                              if (!busy &&
                                  health != null &&
                                  health.ok &&
                                  health.changedAt != null &&
                                  DateTime.now().difference(health.changedAt!) <
                                      vpsNewNodeFor &&
                                  health.added.isNotEmpty)
                                tr(
                                  context,
                                  '新增 ${health.added.length} 个节点',
                                  '${health.added.length} new nodes',
                                ),
                            ].join(' · '),
                          ),
                        ],
                      ),
                      style: vpsText(p, size: 12.5, color: p.soft),
                    ),
                  ],
                ),
              ),
              if (profile.url.isNotEmpty) ...[
                Tooltip(
                  message: tr(context, '手机扫码导入', 'Scan with a phone'),
                  child: VpsPressable(
                    onTap: () => setState(() => _qr = !_qr),
                    selected: _qr,
                    semanticLabel: tr(context, '手机扫码导入', 'Scan with a phone'),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: VpsIconView(
                        VpsIcon.qr,
                        size: 18,
                        color: _qr ? p.accent : p.soft,
                      ),
                    ),
                  ),
                ),
                VpsPressable(
                  onTap: busy ? null : onUpdate,
                  semanticLabel: context.appLocalizations.update,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: VpsIconView(
                      VpsIcon.refresh,
                      size: 18,
                      color: busy ? p.accent : p.soft,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (failing != null) ...[
            const SizedBox(height: 10),
            Text(
              failing,
              style: vpsText(p, size: 12.5, color: p.warn, height: 1.45),
            ),
          ],
          if (profile.url.isNotEmpty &&
              (_replacing ||
                  (!busy && (linkChanged || health?.ok == false)))) ...[
            const SizedBox(height: 10),
            if (_replacing)
              VpsImportField(
                key: ValueKey(profile.id),
                replace: widget.onReplace,
                onAdded: _closeReplacement,
                onCancel: _closeReplacement,
              )
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: VpsButton(
                  label: tr(context, '替换链接', 'Replace link'),
                  icon: VpsIcon.paste,
                  filled:
                      linkChanged || (health?.deadAt(DateTime.now()) ?? false),
                  onTap: () => setState(() => _replacing = true),
                ),
              ),
          ],
          if (total > 0 || expire != null) ...[
            const SizedBox(height: 14),
            if (total > 0) VpsBar(value: ratio),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: total > 0
                    ? WrapAlignment.spaceBetween
                    : WrapAlignment.end,
                spacing: 12,
                runSpacing: 4,
                children: [
                  if (total > 0)
                    Text(
                      tr(
                        context,
                        '已用 ${used.traffic.spaced} / ${total.traffic.spaced}',
                        'Used ${used.traffic.spaced} of ${total.traffic.spaced}',
                      ),
                      style: vpsText(p, size: 12.5, color: p.soft),
                    ),
                  if (expire != null)
                    Text(expire, style: vpsText(p, size: 12.5, color: p.soft)),
                ],
              ),
            ),
          ],
          if (hasSubscriptionExtras(sub)) ...[
            const SizedBox(height: 14),
            VpsSubscriptionExtras(info: sub),
          ],
          if (profile.url.isNotEmpty && _qr) ...[
            const SizedBox(height: 14),
            VpsQrPanel(link: shareableLink(profile.url)),
          ],
        ],
      ),
    );
  }
}

String _ago(BuildContext context, DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return tr(context, '刚刚', 'just now');
  if (d.inHours < 1) {
    return tr(context, '${d.inMinutes} 分钟前', '${d.inMinutes} min ago');
  }
  if (d.inDays < 1) {
    return tr(context, '${d.inHours} 小时前', '${d.inHours} h ago');
  }
  return tr(context, '${d.inDays} 天前', '${d.inDays} d ago');
}
