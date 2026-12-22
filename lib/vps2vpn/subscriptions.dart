// The subscriptions page: which one is in use, what each has left, and the
// actions of each. Settings opens it from one row.

import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/views/profiles/edit.dart' show renameProfile;
import 'package:fl_clash/vps2vpn/account.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:fl_clash/vps2vpn/devices.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/profile_health.dart';
import 'package:fl_clash/vps2vpn/qr_view.dart';
import 'package:fl_clash/vps2vpn/shell.dart';
import 'package:fl_clash/vps2vpn/subscription_notice.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart' show BannerLevel;

/// "已用 15 GB / 200 GB", or null when the server sends no traffic.
String? _usageText(BuildContext context, SubscriptionInfo? info) {
  if (info == null || info.total <= 0) return null;
  final used = info.used.traffic.spaced;
  final total = info.total.traffic.spaced;
  return tr(context, '已用 $used / $total', 'Used $used of $total');
}

String? _expiryText(BuildContext context, SubscriptionInfo? info) {
  final date = info?.expireDate;
  if (date == null) return null;
  final day = vpsDateText(context, date);
  return DateTime.now().isBefore(date)
      ? tr(context, '$day到期', 'Expires $day')
      : tr(context, '已于$day到期', 'Expired $day');
}

/// Settings: the subscription in use in one line, and the way to all of them.
class VpsSubscriptionsRow extends ConsumerWidget {
  const VpsSubscriptionsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = VpsPalette.of(context);
    final count = ref.watch(profilesProvider.select((s) => s.length));
    final current = ref.watch(currentProfileProvider);
    final account = ref.watch(vpsMemberNowProvider).value;
    final health = ref.watch(
      vpsProfileHealthProvider.select((m) => m[current?.id]),
    );
    final member = account?.member;
    final info = current?.subscriptionInfo;
    final String subtitle;
    if (current == null) {
      subtitle = count == 0
          ? tr(context, '还没有订阅，在这里导入', 'None yet; import one here')
          : tr(context, '共 $count 个，都没有在使用', '$count imported, none in use');
    } else {
      final name = current.realLabel;
      subtitle = [
        tr(context, '正在使用「$name」', 'Using "$name"'),
        ?member == null
            ? _usageText(context, info)
            : vpsMemberUsageText(context, member),
        ?member == null
            ? _expiryText(context, info)
            : vpsMemberExpiryText(context, member, withDate: true),
        if (count > 1) tr(context, '共 $count 个', '$count in all'),
      ].join(' · ');
    }
    final trouble =
        current != null &&
        (account?.linkChanged == true ||
            (account != null && vpsAccountBlock(account) != null) ||
            health?.ok == false);
    return VpsCard(
      highlight: count == 0,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      child: VpsRow(
        icon: VpsIcon.servers,
        title: tr(context, '订阅', 'Subscriptions'),
        subtitle: subtitle,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (trouble) ...[
              Flexible(
                child: VpsChip(
                  label: tr(context, '需要处理', 'Needs attention'),
                  color: p.warn,
                ),
              ),
              const SizedBox(width: 8),
            ],
            VpsIconView(VpsIcon.chevron, size: 18, color: p.muted),
          ],
        ),
        onTap: () => vpsTab.value = vpsTabSubs,
      ),
    );
  }
}

class VpsSubscriptionsPage extends ConsumerStatefulWidget {
  const VpsSubscriptionsPage({super.key});

  @override
  ConsumerState<VpsSubscriptionsPage> createState() =>
      _VpsSubscriptionsPageState();
}

class _VpsSubscriptionsPageState extends ConsumerState<VpsSubscriptionsPage> {
  bool _updating = false;

  static void _back() => vpsTab.value = vpsTabMe;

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

  Future<void> _delete(Profile profile) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final action = container.read(profilesActionProvider.notifier);
    final users = await action.providerUsers(profile);
    if (!mounted) return;
    final inUse = container.read(currentProfileIdProvider) == profile.id;
    final next = container
        .read(profilesProvider)
        .where((p) => p.id != profile.id)
        .firstOrNull;
    final name = profile.realLabel;
    final sure = await dialogs.showMessage(
      title: tr(context, '删除「$name」', 'Delete "$name"'),
      confirmText: context.appLocalizations.delete,
      destructive: true,
      message: TextSpan(
        text: users.isNotEmpty
            ? context.appLocalizations.providerInUse(
                name,
                users.map((p) => p.realLabel).join(', '),
              )
            : !inUse
            ? tr(
                context,
                '不影响正在使用的订阅。以后要用它，需要重新导入链接。',
                'The one in use is not affected. To use this one again you '
                    'need to import its link.',
              )
            : next == null
            ? tr(
                context,
                '这是唯一的订阅，删除后会断开连接，需要重新导入链接才能再连接。',
                'This is the only one: deleting it disconnects you, and you '
                    'need to import a link to connect again.',
              )
            : tr(
                context,
                '它正在使用，删除后会改用「${next.realLabel}」。',
                'It is in use. After deleting it, "${next.realLabel}" is '
                    'used instead.',
              ),
      ),
    );
    if (sure == true) await action.deleteProfile(profile.id);
  }

  @override
  Widget build(BuildContext context) {
    final profiles = ref.watch(profilesProvider);
    final currentId = ref.watch(currentProfileIdProvider);
    final remote = profiles.where((p) => p.type == ProfileType.url).length;
    final compact = VpsImportField.compactLayout(context);
    final using = profiles.where((p) => p.id == currentId);
    final idle = profiles.where((p) => p.id != currentId);

    Widget card(Profile profile) => Padding(
      key: ValueKey(profile.id),
      padding: const EdgeInsets.only(bottom: 12),
      child: _SubscriptionCard(
        profile: profile,
        inUse: profile.id == currentId,
        onUse: () =>
            ref.read(currentProfileIdProvider.notifier).value = profile.id,
        onUpdate: _updating ? null : () => _updateProfiles([profile]),
        onReplace: (link) => _replaceLink(profile, link),
        onRename: () => renameProfile(context, ref, profile),
        onDelete: () => _delete(profile),
      ),
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: VpsPage(
        back: (label: tr(context, '设置', 'Settings'), onTap: _back),
        title: tr(context, '订阅', 'Subscriptions'),
        // One subscription has its own update on its card.
        action: remote < 2
            ? null
            : VpsButton(
                label: _updating
                    ? context.appLocalizations.loading
                    : tr(context, '全部更新', 'Update all'),
                icon: VpsIcon.refresh,
                onTap: _updating ? null : () => _updateProfiles(profiles),
              ),
        children: [
          if (using.isNotEmpty) ...[
            VpsSectionTitle(tr(context, '正在使用', 'In use')),
            for (final profile in using) card(profile),
            const VpsDevicesRow(),
            const SizedBox(height: 12),
          ],
          if (idle.isNotEmpty) ...[
            VpsSectionTitle(
              tr(context, '未使用（${idle.length}）', 'Not in use (${idle.length})'),
            ),
            for (final profile in idle) card(profile),
            const SizedBox(height: 12),
          ],
          VpsSectionTitle(
            profiles.isEmpty
                ? tr(context, '导入订阅', 'Import a subscription')
                : tr(context, '导入更多订阅', 'Import another'),
          ),
          VpsCard(
            highlight: profiles.isEmpty,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact) ...[
                  Text(
                    tr(
                      context,
                      '粘贴或输入订阅链接后点击「导入」，也可以导入本地配置文件',
                      'Paste or type the link, then ${vpsClick()} "Import"; or '
                          'import a local config file',
                    ),
                    style: vpsText(
                      VpsPalette.of(context),
                      size: 13,
                      color: VpsPalette.of(context).soft,
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                // In use: the next step is connecting, which lives on Home.
                VpsImportField(
                  withFile: true,
                  onAdded: () => vpsTab.value = vpsTabHome,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SubscriptionCard extends ConsumerStatefulWidget {
  const _SubscriptionCard({
    required this.profile,
    required this.inUse,
    required this.onUse,
    required this.onUpdate,
    required this.onReplace,
    required this.onRename,
    required this.onDelete,
  });

  final Profile profile;
  final bool inUse;
  final VoidCallback onUse;
  final VoidCallback? onUpdate;
  final Future<String?> Function(String link) onReplace;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  ConsumerState<_SubscriptionCard> createState() => _SubscriptionCardState();
}

class _SubscriptionCardState extends ConsumerState<_SubscriptionCard> {
  bool _replacing = false;
  bool _qr = false;

  @override
  void didUpdateWidget(_SubscriptionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.profile;
    final current = widget.profile;
    if (before.url != current.url ||
        before.ageSecretKey != current.ageSecretKey) {
      _replacing = false;
    }
  }

  void _closeReplacement() => setState(() => _replacing = false);

  String _source(BuildContext context) {
    final profile = widget.profile;
    if (profile.type != ProfileType.url) {
      return tr(context, '本机配置，不会自动更新', 'On this device; no updates');
    }
    final host = vpsLinkSource(profile.url);
    return host == null || profile.realLabel == host
        ? tr(context, '订阅链接', 'Subscription link')
        : tr(context, '来自 $host', 'From $host');
  }

  String? _updated(BuildContext context, bool busy, VpsProfileHealth? health) {
    if (busy) return tr(context, '正在更新…', 'Updating…');
    final at = widget.profile.lastUpdateDate;
    if (at == null) return null;
    final ago = _ago(context, at);
    final changed = health?.changedAt;
    final fresh =
        health != null &&
        health.ok &&
        changed != null &&
        health.added.isNotEmpty &&
        DateTime.now().difference(changed) < vpsNewNodeFor;
    return [
      tr(context, '上次更新：$ago', 'Updated $ago'),
      if (fresh)
        tr(
          context,
          '新增 ${health.added.length} 个节点',
          '${health.added.length} new nodes',
        ),
    ].join(' · ');
  }

  Widget _head(BuildContext context, VpsPalette p) {
    final inUse = widget.inUse;
    return Row(
      children: [
        AnimatedContainer(
          duration: vpsTime(context, VpsMotion.medium),
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: inUse ? p.accentWash : p.track,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(VpsRadius.small),
              side: BorderSide(color: inUse ? const Color(0x00000000) : p.line),
            ),
          ),
          child: VpsIconView(
            widget.profile.type == ProfileType.url
                ? VpsIcon.servers
                : VpsIcon.file,
            size: 17,
            color: inUse ? p.accent : p.soft,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.profile.realLabel,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: vpsText(p, size: 16, weight: FontWeight.w600),
              ),
              Text(
                _source(context),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: vpsText(p, size: 12.5, color: p.soft),
              ),
            ],
          ),
        ),
        if (inUse) ...[
          const SizedBox(width: 12),
          VpsChip(
            label: tr(context, '使用中', 'In use'),
            color: p.accent,
            tinted: true,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final inUse = widget.inUse;
    final remote = profile.url.isNotEmpty;
    final l10n = context.appLocalizations;
    final p = VpsPalette.of(context);
    final busy = ref.watch(
      updatingKeysProvider.select((k) => k.contains(profile.updatingKey)),
    );
    final health = ref.watch(
      vpsProfileHealthProvider.select((m) => m[profile.id]),
    );
    final failing = busy || _replacing ? null : vpsFailingText(context, health);
    final account = inUse ? ref.watch(vpsMemberNowProvider).value : null;
    // The panel no longer takes this link: the new one replaces it here
    // rather than being imported beside it, even before an update failed.
    final linkChanged = account?.linkChanged == true;
    final member = account?.member;
    final info = profile.subscriptionInfo;
    final usage = _usageText(context, info);
    final expiry = _expiryText(context, info);
    final updated = _updated(context, busy, health);
    return VpsCard(
      highlight: inUse,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _head(context, p),
          const SizedBox(height: 12),
          if (member == null) ...[
            if (usage != null) ...[
              VpsFact(icon: VpsIcon.data, text: usage),
              const SizedBox(height: 8),
              VpsBar(value: info?.usage ?? 0),
              const SizedBox(height: 8),
            ],
            if (expiry != null) ...[
              VpsFact(icon: VpsIcon.calendar, text: expiry),
              const SizedBox(height: 6),
            ],
          ],
          if (account != null) ...[
            const VpsAccountInfo(),
            const SizedBox(height: 8),
          ],
          if (updated != null) VpsFact(icon: VpsIcon.refresh, text: updated),
          if (failing != null) ...[
            const SizedBox(height: 10),
            Text(
              failing,
              style: vpsText(p, size: 12.5, color: p.warn, height: 1.45),
            ),
          ],
          if (hasSubscriptionExtras(info)) ...[
            const SizedBox(height: 14),
            VpsSubscriptionExtras(info: info),
          ],
          if (remote && _replacing) ...[
            const SizedBox(height: 14),
            VpsImportField(
              key: ValueKey(profile.id),
              replace: widget.onReplace,
              onAdded: _closeReplacement,
              onCancel: _closeReplacement,
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!inUse)
                VpsButton(
                  label: tr(context, '使用这个', 'Use this one'),
                  icon: VpsIcon.tick,
                  filled: true,
                  onTap: widget.onUse,
                ),
              if (remote &&
                  !_replacing &&
                  !busy &&
                  (linkChanged || health?.ok == false))
                VpsButton(
                  label: tr(context, '替换链接', 'Replace link'),
                  icon: VpsIcon.paste,
                  filled:
                      inUse &&
                      (linkChanged ||
                          (health?.deadAt(DateTime.now()) ?? false)),
                  onTap: () => setState(() => _replacing = true),
                ),
              if (member != null)
                VpsMemberCentreButton(
                  url: profile.url,
                  block: vpsAccountBlock(account!),
                ),
              if (remote) ...[
                VpsButton(
                  label: busy ? l10n.loading : l10n.update,
                  icon: VpsIcon.refresh,
                  onTap: busy ? null : widget.onUpdate,
                ),
                VpsButton(
                  label: _qr
                      ? tr(context, '收起二维码', 'Hide QR code')
                      : tr(context, '手机扫码导入', 'Scan with a phone'),
                  icon: VpsIcon.qr,
                  onTap: () => setState(() => _qr = !_qr),
                ),
              ],
              VpsButton(
                label: tr(context, '改名', 'Rename'),
                onTap: widget.onRename,
              ),
              VpsButton(label: l10n.delete, onTap: widget.onDelete),
            ],
          ),
          if (remote && _qr) ...[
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
