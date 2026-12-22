// vps2vpn simple-mode window: our own sidebar (wide) or floating tab bar
// (narrow) around five pages. Replaces FlClash's shell while advanced mode
// is off.

import 'dart:io';
import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/account.dart';
import 'package:fl_clash/vps2vpn/claude_check.dart';
import 'package:fl_clash/vps2vpn/check.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/local_network.dart';
import 'package:fl_clash/vps2vpn/mine.dart';
import 'package:fl_clash/vps2vpn/notice.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/servers.dart';
import 'package:fl_clash/vps2vpn/subscriptions.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart'
    show SliverPrismList, sheetScrollController;
import 'package:prism_ui/prism_ui.dart' show Theme;

/// The open tab; pages switch it (e.g. the home button opens "Me").
/// VPS2VPN_TAB (0-4) opens a page at start; used for test screenshots.
final vpsTab = ValueNotifier<int>(
  (int.tryParse(Platform.environment['VPS2VPN_TAB'] ?? '') ?? 0).clamp(0, 4),
);

const vpsTabHome = 0;
const vpsTabServers = 1;
const vpsTabCheck = 2;
const vpsTabClaude = 3;
const vpsTabMe = 4;

/// The subscriptions page, opened from Settings: no entry of its own in the
/// navigation, which keeps Settings lit.
const vpsTabSubs = 5;

class VpsShell extends StatefulWidget {
  const VpsShell({super.key});

  @override
  State<VpsShell> createState() => _VpsShellState();
}

class _VpsShellState extends State<VpsShell> {
  // Move the existing page between the sidebar and bottom bar layouts.
  final _bodyKey = GlobalKey();

  /// Ctrl+1 to Ctrl+5 (⌘ on macOS) open the pages in the sidebar's order.
  static final _shortcuts = <ShortcutActivator, VoidCallback>{
    for (final (i, key) in const [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
    ].indexed) ...{
      SingleActivator(key, control: true): () => vpsTab.value = i,
      SingleActivator(key, meta: true): () => vpsTab.value = i,
    },
  };

  static const _pages = [
    VpsHomePage(),
    VpsServersPage(),
    VpsCheckPage(),
    VpsClaudePage(),
    VpsMePage(),
    VpsSubscriptionsPage(),
  ];

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // Our pages sit outside prism_ui's Scaffold, so give them the app's font
    // (and no debug underline) here.
    final page = DefaultTextStyle(
      style: Theme.of(context).bodyTextStyle.copyWith(
        decoration: TextDecoration.none,
        color: VpsPalette.of(context).text,
        fontFamily: vpsFont,
        fontFamilyFallback: vpsFontFallback,
      ),
      child: VpsBackdrop(
        // Pages and the tab bar keep clear of Android's system bars.
        child: SafeArea(
          minimum: EdgeInsets.only(bottom: keyboard),
          child: LayoutBuilder(
            builder: (context, c) {
              final wide = c.maxWidth >= _wideFrom;
              return ValueListenableBuilder<int>(
                valueListenable: vpsTab,
                builder: (context, tab, _) {
                  final nav = tab == vpsTabSubs ? vpsTabMe : tab;
                  final body = AnimatedSwitcher(
                    key: _bodyKey,
                    duration: vpsTime(context, VpsMotion.medium),
                    switchInCurve: VpsMotion.settle,
                    // Cross-fading two pages superimposes their headings and
                    // text. Only the incoming page slides and fades in.
                    layoutBuilder: (current, _) =>
                        SizedBox.expand(child: current),
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                        position: Tween(
                          begin: const Offset(0, 0.015),
                          end: Offset.zero,
                        ).animate(a),
                        child: child,
                      ),
                    ),
                    child: KeyedSubtree(key: ValueKey(tab), child: _pages[tab]),
                  );
                  if (wide) {
                    return Row(
                      children: [
                        _SideNav(tab: nav),
                        Expanded(child: body),
                      ],
                    );
                  }
                  final margin = c.maxWidth < 360 ? 8.0 : 16.0;
                  // Give the page its own scroll viewport. No buttons or
                  // half-lines can show through or below the navigation.
                  return Column(
                    children: [
                      Expanded(
                        child: ClipRect(
                          child: _BottomFade(show: keyboard == 0, child: body),
                        ),
                      ),
                      if (keyboard == 0)
                        Padding(
                          padding: EdgeInsets.fromLTRB(margin, 6, margin, 8),
                          child: _BottomNav(tab: nav),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
    return CallbackShortcuts(
      bindings: _shortcuts,
      child: Focus(autofocus: true, skipTraversal: true, child: page),
    );
  }
}

/// Fades the page itself out above the navigation. Painting the background
/// colour over it drew a band across the window's glow.
class _BottomFade extends StatelessWidget {
  const _BottomFade({required this.show, required this.child});

  static const _height = 18.0;

  /// A flag, so the page keeps its state when the keyboard opens.
  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (r) => LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFF000000),
        show ? const Color(0x00000000) : const Color(0xFF000000),
      ],
      stops: [1 - min(1, _height / r.height), 1],
    ).createShader(r),
    child: child,
  );
}

const _wideFrom = 760.0;
const _sideWidth = 224.0;
final _sideBlur = ImageFilter.blur(
  sigmaX: 40,
  sigmaY: 40,
  tileMode: TileMode.clamp,
);

Color _sideGlass(VpsPalette p) =>
    p.side.withValues(alpha: p.dark ? 0.62 : 0.70);

/// What simple mode's title bar paints: the strip above the page and, on a
/// wide window, the sidebar's glass carried up to the top edge.
class VpsTitleBarBackdrop extends StatelessWidget {
  const VpsTitleBarBackdrop({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    final strip = VpsBackdrop.above(lift: height);
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < _wideFrom) return strip;
        final p = VpsPalette.of(context);
        return Stack(
          children: [
            Positioned.fill(child: strip),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: _sideWidth,
              child: ClipRect(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      top: 0,
                      width: c.maxWidth,
                      height: c.maxHeight,
                      child: ImageFiltered(
                        imageFilter: _sideBlur,
                        child: strip,
                      ),
                    ),
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: _sideGlass(p),
                          border: Border(right: BorderSide(color: p.line)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

List<(VpsIcon, String)> _tabs(BuildContext context) => [
  (VpsIcon.home, tr(context, '概览', 'Overview')),
  (VpsIcon.servers, tr(context, '节点', 'Nodes')),
  (VpsIcon.check, tr(context, '检测', 'Check')),
  (VpsIcon.sparkle, 'Claude'),
  (VpsIcon.me, tr(context, '设置', 'Settings')),
];

class _SideNav extends StatefulWidget {
  const _SideNav({required this.tab});

  final int tab;

  @override
  State<_SideNav> createState() => _SideNavState();
}

class _SideNavState extends State<_SideNav> {
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    _scroll = sheetScrollController(context);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    // Frosted glass, like the macOS sidebar: the state's light behind the
    // window shows through, blurred, so the sidebar sits above the content
    // instead of being a grey slab beside it.
    return ClipRect(
      child: BackdropFilter(
        filter: _sideBlur,
        child: Container(
          width: _sideWidth,
          decoration: BoxDecoration(
            color: _sideGlass(p),
            border: Border(right: BorderSide(color: p.line)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
          child: LayoutBuilder(
            builder: (context, bounds) => SingleChildScrollView(
              controller: _scroll,
              clipBehavior: Clip.none,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: bounds.maxHeight),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [_sideColumn(context, p), const _SideStatus()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sideColumn(BuildContext context, VpsPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Row(
            children: [
              const VpsLogo(size: 30),
              const SizedBox(width: 12),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'vps2vpn',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: vpsText(
                        p,
                        size: 16,
                        weight: FontWeight.w600,
                        spacing: 0.2,
                      ),
                    ),
                    Text(
                      tr(context, '私有网络', 'Private network'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: vpsText(p, size: 11.5, color: p.soft),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 30),
        for (final (i, (icon, label)) in _tabs(context).indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _NavItem(
              icon: icon,
              label: label,
              selected: i == widget.tab,
              onTap: () => vpsTab.value = i,
            ),
          ),
      ],
    );
  }
}

/// Bottom of the sidebar: connection state, the line in use and live speed.
/// Tapping it opens the overview.
class _SideStatus extends ConsumerWidget {
  const _SideStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = VpsPalette.of(context);
    final isStart = ref.watch(isStartProvider);
    final suspended = isStart && ref.watch(suspendProvider);
    final on = isStart && !suspended;
    final hasProfile = ref.watch(profilesProvider.select((s) => s.isNotEmpty));
    final group = ref.watch(vpsMainGroupProvider);
    final candidate = group == null
        ? null
        : on
        ? ref.watch(
            groupsProvider.select((groups) => groups.getGroup(group.name)?.now),
          )
        : ref.watch(selectedProxyNameProvider(group.name));
    final line = candidate == null || candidate.isEmpty ? null : candidate;
    final now = on
        ? ref.watch(
            trafficsProvider.select((state) => state.lastOr(const Traffic())),
          )
        : const Traffic();
    // Same order as the overview: a refused account or a silent line is not
    // "connected", whatever the Core says.
    final block = vpsAccountBlock(ref.watch(vpsMemberNowProvider).value);
    final delay = group == null || !on
        ? null
        : ref.watch(
            delayProvider(proxyName: group.name, testUrl: group.testUrl),
          );
    final lineDown = on && delay != null && delay < 0;
    final localNet = lineDown ? ref.watch(vpsLocalNetProvider).value : null;
    final (title, dotColor) = !hasProfile
        ? (tr(context, '未导入订阅', 'No subscription'), p.muted)
        : block != null
        ? (vpsAccountBlockReason(context, block), p.bad)
        : suspended
        ? (tr(context, '已暂停', 'Paused'), p.warn)
        : localNet == VpsLocalNet.offline
        ? (tr(context, '本机没有联网', 'This computer is offline'), p.warn)
        : localNet == VpsLocalNet.portal
        ? (tr(context, '网络需要先登录', 'This network needs sign-in'), p.warn)
        : lineDown
        ? (tr(context, '线路无响应', 'Line not responding'), p.warn)
        : on
        ? (tr(context, '已连接', 'Connected'), p.good)
        : (tr(context, '未连接', 'Not connected'), p.muted);
    final glow = dotColor == p.good;
    final small = vpsText(p, size: 11.5, color: p.soft, tabular: true);
    return VpsPressable(
      onTap: () => vpsTab.value = vpsTabHome,
      radius: VpsRadius.medium,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
        decoration: ShapeDecoration(
          color: p.card,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(VpsRadius.medium),
            side: BorderSide(color: p.line),
          ),
          shadows: p.raise,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AnimatedContainer(
                  duration: vpsTime(context, VpsMotion.medium),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor,
                    boxShadow: glow
                        ? [
                            BoxShadow(
                              color: p.good.withValues(alpha: 0.55),
                              blurRadius: 8,
                            ),
                          ]
                        : const [],
                  ),
                ),
                const SizedBox(width: 9),
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: vpsText(p, size: 13, weight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            if (hasProfile && line != null) ...[
              const SizedBox(height: 6),
              Text(
                vpsNodeLabel(context, friendlyLineName(context, line)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: vpsText(p, size: 12, color: p.soft),
              ),
            ],
            AnimatedSize(
              duration: vpsTime(context, VpsMotion.medium),
              curve: VpsMotion.settle,
              alignment: Alignment.topLeft,
              child: on
                  ? Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Container(
                        padding: const EdgeInsets.only(top: 10),
                        decoration: BoxDecoration(
                          border: Border(top: BorderSide(color: p.line)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '↓ ${now.down.traffic.spaced}/s',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: small,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                '↑ ${now.up.traffic.spaced}/s',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: small,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabFill extends StatefulWidget {
  const _TabFill({
    required this.selected,
    required this.radius,
    this.padding,
    required this.child,
  });

  final bool selected;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Widget child;

  @override
  State<_TabFill> createState() => _TabFillState();
}

class _TabFillState extends State<_TabFill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final fill = widget.selected
        ? p.selected
        : _hover
        ? p.selected.withValues(alpha: p.selected.a * 0.55)
        : p.selected.withValues(alpha: 0);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: vpsTime(context, VpsMotion.fast),
        curve: VpsMotion.settle,
        padding: widget.padding,
        decoration: ShapeDecoration(
          color: fill,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        ),
        child: widget.child,
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final VpsIcon icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    return VpsPressable(
      onTap: onTap,
      selected: selected,
      child: _TabFill(
        selected: selected,
        radius: VpsRadius.small,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            VpsIconView(icon, size: 18, color: selected ? p.accent : p.muted),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: vpsText(
                  p,
                  size: 14,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? p.text : p.soft,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.tab});

  final int tab;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(VpsRadius.large),
      side: BorderSide(color: p.line),
    );
    return Container(
      height: 66,
      padding: const EdgeInsets.all(6),
      decoration: ShapeDecoration(
        color: p.card,
        shape: shape,
        shadows: p.raise,
      ),
      child: _bar(context, p),
    );
  }

  Widget _bar(BuildContext context, VpsPalette p) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 390;
    final tabs = _tabs(context);
    return Row(
      children: [
        for (final (i, (icon, label)) in tabs.indexed)
          Expanded(
            child: VpsPressable(
              onTap: () => vpsTab.value = i,
              selected: i == tab,
              radius: VpsRadius.large,
              child: _TabFill(
                selected: i == tab,
                radius: VpsRadius.large,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    VpsIconView(
                      icon,
                      size: 21,
                      color: i == tab ? p.accent : p.muted,
                    ),
                    const SizedBox(height: 3),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          compact && i == vpsTabHome
                              ? tr(context, '概览', 'Home')
                              : label,
                          semanticsLabel: label,
                          maxLines: 1,
                          textScaler: MediaQuery.textScalerOf(
                            context,
                          ).clamp(maxScaleFactor: compact ? 1.1 : 1.3),
                          style: vpsText(
                            p,
                            size: 11,
                            weight: i == tab
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: i == tab ? p.accent : p.soft,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Page frame with a title, optional actions and a scrolling body.
class VpsPage extends StatelessWidget {
  const VpsPage({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    required this.children,
    this.lazy,
    this.back,
  });

  final String title;
  final String? subtitle;
  final Widget? action;
  final List<Widget> children;

  /// Rows after [children] that are built only as they scroll into view, for
  /// a list that can be thousands long (#197). Both callbacks get the width
  /// of the content column.
  final VpsLazyRows? lazy;

  /// Where a page opened from another leads back to, named above the title.
  final ({String label, VoidCallback onTap})? back;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 600;
        final side = wide ? 36.0 : 16.0;
        final short = !wide && MediaQuery.sizeOf(context).height < 480;
        // A Wrap inside a Row gets unbounded width. Move text actions
        // below the title when there is little room for both.
        final separate =
            action != null &&
            subtitle != null &&
            (c.maxWidth < 380 ||
                (!wide && MediaQuery.textScalerOf(context).scale(14) > 16));
        final under = !wide && !separate && action != null && subtitle != null;
        final note = subtitle == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  subtitle!,
                  style: vpsText(p, size: 14, color: p.soft),
                ),
              );
        final padding = EdgeInsets.fromLTRB(
          side,
          wide
              ? 30
              : short
              ? 8
              : 18,
          side,
          (MediaQuery.sizeOf(context).width < _wideFrom ? 24 : 36) +
              MediaQuery.paddingOf(context).bottom,
        );
        Widget column(Widget child) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 940),
            child: child,
          ),
        );
        final head = column(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (back case final back?) _BackLink(back.label, back.onTap),
              Row(
                crossAxisAlignment: under
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: vpsText(
                            p,
                            size: wide ? 28 : 23,
                            weight: FontWeight.w600,
                            spacing: -0.7,
                          ),
                        ),
                        if (!under) ?note,
                      ],
                    ),
                  ),
                  if (!separate) ?action,
                ],
              ),
              if (separate) ...[
                const SizedBox(height: 10),
                Align(alignment: Alignment.centerLeft, child: action),
              ],
              if (under) ?note,
              SizedBox(height: short ? 8 : 22),
              const VpsErrorNotice(),
              // Blocks arrive one after another, top to bottom.
              for (final (i, child) in children.indexed)
                VpsEnter(key: child.key, index: i, child: child),
            ],
          ),
        );
        final lazy = this.lazy;
        if (lazy == null) {
          return SingleChildScrollView(padding: padding, child: head);
        }
        final width = min(c.maxWidth - padding.horizontal, 940.0);
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: padding.copyWith(bottom: 0),
              sliver: SliverToBoxAdapter(child: head),
            ),
            SliverPadding(
              padding: padding.copyWith(top: 0),
              sliver: SliverPrismList(
                // About one row of node cards; corrected as rows lay out.
                estimatedItemExtent: 120,
                itemCount: lazy.count(width),
                itemBuilder: (context, i) =>
                    column(lazy.builder(context, i, width)),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _BackLink extends StatelessWidget {
  const _BackLink(this.label, this.onTap);

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: VpsPressable(
        onTap: onTap,
        semanticLabel: tr(context, '返回$label', 'Back to $label'),
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(0, 8, 12, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                RotatedBox(
                  quarterTurns: 2,
                  child: VpsIconView(
                    VpsIcon.chevron,
                    size: 16,
                    color: p.accent,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: vpsText(
                    p,
                    size: 13.5,
                    weight: FontWeight.w600,
                    color: p.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// See [VpsPage.lazy].
typedef VpsLazyRows = ({
  int Function(double width) count,
  Widget Function(BuildContext context, int index, double width) builder,
});
