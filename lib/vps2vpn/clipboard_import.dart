import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/profile_health.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// [added] is in use; [kept] was imported while another one stays in use.
enum VpsImportResult { added, kept, failed }

/// The subscription link on the clipboard. A plain URL, a share link, or a
/// clash://install-config?url=… wrapper all come down to one link; [strict]
/// keeps any provider's subscription, so an ordinary web address is none.
Future<String?> vpsClipboardLink({bool strict = false}) async {
  final String? text;
  try {
    text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  } catch (_) {
    return null;
  }
  final raw = profileUrlFromQrCodes([text]);
  if (raw == null) return null;
  final link = vpsSubscriptionLink(raw);
  return !strict || vpsLooksLikeSubscription(text!.trim(), link) ? link : null;
}

final _subscriptionPath = RegExp(
  r'(^|/)(s|sub|subs|subscribe|subscription|link|clash|getsub|api/v\d+/client)(/|$)'
  r'|\.ya?ml$|\.conf$',
  caseSensitive: false,
);
const _subscriptionQuery = {
  'token',
  'sub',
  'subscribe',
  'clash',
  'target',
  'flag',
  'mu',
};

bool vpsLooksLikeSubscription(String copied, String link) {
  if (vpsApiBase(link) != null || copied.isShareLink) return true;
  if (linkSchemes.contains(Uri.tryParse(copied)?.scheme)) return true;
  final uri = Uri.tryParse(link);
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    return false;
  }
  return _subscriptionPath.hasMatch(uri.path) ||
      uri.queryParameters.keys.any(
        (k) => _subscriptionQuery.contains(k.toLowerCase()),
      );
}

/// The profile that already holds [link]'s subscription: the same link or,
/// for a vps2vpn panel, the same account however the link is written
/// (http or https, with or without `?format=clash`). Null when none does.
Profile? vpsProfileWithLink(Iterable<Profile> profiles, String link) {
  final wanted = link.trim();
  final base = vpsApiBase(wanted);
  for (final profile in profiles) {
    final url = profile.url.trim();
    if (url.isEmpty) continue;
    if (url == wanted || (base != null && vpsApiBase(url) == base)) {
      return profile;
    }
  }
  return null;
}

Future<VpsImportResult> vpsImportLink(
  WidgetRef ref,
  String link, {
  bool use = false,
}) => _imported(
  ref,
  () => ref
      .read(profilesActionProvider.notifier)
      .importProfileFromLink(link, use: use),
);

Future<VpsImportResult> _imported(
  WidgetRef ref,
  Future<Profile?> Function() add,
) async {
  final container = ProviderScope.containerOf(ref.context, listen: false);
  try {
    final profile = await add();
    if (profile == null) return VpsImportResult.failed;
    final current = container.read(currentProfileProvider);
    if (current == null || current.id == profile.id) {
      return VpsImportResult.added;
    }
    dialogs.showBanner(vpsKeptText(profile.realLabel, current.realLabel));
    return VpsImportResult.kept;
  } catch (_) {
    return VpsImportResult.failed;
  }
}

/// Said once [label] is imported and [current] stays in use.
String vpsKeptText(String label, String current) =>
    currentAppLocalizations.localeName.startsWith('zh')
    ? '已导入「$label」，仍在使用「$current」。要改用它，请到「设置」里的「订阅」'
    : 'Imported "$label"; "$current" is still in use. '
          'To switch, open Subscriptions in Settings';

/// Points [profile] at [link] and downloads it; the old link stays when the
/// new one fails. Answers why it failed, or null.
Future<String?> vpsReplaceProfileLink(
  ProviderContainer container,
  Profile profile,
  String link,
) async {
  final current = container.read(profilesProvider).getProfile(profile.id);
  if (current == null ||
      current.type != profile.type ||
      current.url != profile.url ||
      current.ageSecretKey != profile.ageSecretKey) {
    return currentAppLocalizations.updateFailed;
  }
  try {
    final applied = await container
        .read(profilesActionProvider.notifier)
        .changeProfileSource(current.copyWith(url: link), showLoading: true);
    return applied ? null : currentAppLocalizations.updateFailed;
  } catch (e) {
    return vpsUpdateErrorText(e);
  }
}

/// The current subscription when the panel no longer knows its link and
/// [link] is a new link from the same panel: that one is replaced, not
/// imported beside it.
Profile? vpsLinkReplaces(WidgetRef ref, String link) {
  final current = ref.read(currentProfileProvider);
  if (current == null ||
      ref.read(vpsMemberNowProvider).value?.linkChanged != true ||
      vpsApiBase(link) == null ||
      vpsLinkSource(link) != vpsLinkSource(current.url)) {
    return null;
  }
  return current;
}

String? vpsImportNote(
  BuildContext context,
  VpsImportResult result,
) => switch (result) {
  VpsImportResult.added || VpsImportResult.kept => null,
  VpsImportResult.failed => tr(
    context,
    '导入失败：请确认链接完整、服务器在线，然后重试。',
    'Not imported. Check the link is complete and the server is up, then try again.',
  ),
};

/// Offers a vps2vpn subscription found on the clipboard, at start and each
/// time the window comes back, once per link. Nothing is imported until the
/// button is pressed, and the link itself is never shown.
class VpsClipboardOffer extends ConsumerStatefulWidget {
  const VpsClipboardOffer({super.key});

  @override
  ConsumerState<VpsClipboardOffer> createState() => _VpsClipboardOfferState();
}

class _VpsClipboardOfferState extends ConsumerState<VpsClipboardOffer> {
  static final _seen = <int>{};
  late final AppLifecycleListener _lifecycle;
  String? _link;
  bool _busy = false;
  String? _note;
  int _lookGeneration = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _look);
    unawaited(_look());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    if (_busy) return;
    final generation = ++_lookGeneration;
    final link = await vpsClipboardLink(strict: true);
    if (!mounted || _busy || generation != _lookGeneration) return;
    setState(() {
      _link = _eligible(link) ? link : null;
      _note = null;
    });
  }

  bool _eligible(String? link) =>
      link != null &&
      !_seen.contains(link.hashCode) &&
      vpsProfileWithLink(ref.read(profilesProvider), link) == null;

  void _dismiss() {
    _lookGeneration++;
    final link = _link;
    if (link != null) _seen.add(link.hashCode);
    setState(() => _link = null);
  }

  Future<void> _import({bool use = false}) async {
    final link = _link;
    if (link == null || _busy) return;
    _lookGeneration++;
    setState(() => _busy = true);
    final current = await vpsClipboardLink(strict: true);
    if (!mounted) return;
    if (current != link || !_eligible(link)) {
      setState(() {
        _busy = false;
        _link = _eligible(current) ? current : null;
        _note = null;
      });
      return;
    }
    final stale = vpsLinkReplaces(ref, link);
    final String? failure;
    if (stale != null) {
      failure = await vpsReplaceProfileLink(
        ProviderScope.containerOf(context, listen: false),
        stale,
        link,
      );
    } else {
      final result = await vpsImportLink(ref, link, use: use);
      failure = mounted ? vpsImportNote(context, result) : null;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _note = failure;
      if (failure == null) {
        _seen.add(link.hashCode);
        _link = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final link = _link;
    if (link == null) return const SizedBox.shrink();
    final p = VpsPalette.of(context);
    final first = ref.watch(profilesProvider.select((s) => s.isEmpty));
    ref.watch(vpsMemberNowProvider.select((s) => s.value?.linkChanged));
    final replaces = vpsLinkReplaces(ref, link) != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: VpsCard(
        padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                VpsIconView(VpsIcon.paste, size: 20, color: p.accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        replaces
                            ? tr(
                                context,
                                '剪贴板里有新的订阅链接，可替换已失效的那条',
                                'A new link on your clipboard can replace the one that stopped working',
                              )
                            : first
                            ? tr(
                                context,
                                '剪贴板里有一个订阅链接',
                                'There is a subscription link on your clipboard',
                              )
                            : tr(
                                context,
                                '剪贴板里有一个新的订阅链接',
                                'There is a new subscription link on your clipboard',
                              ),
                        style: vpsText(p, size: 14, weight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _note ?? tr(context, '是否导入？', 'Import it?'),
                        style: vpsText(
                          p,
                          size: 12.5,
                          color: _note == null ? p.soft : p.warn,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                VpsButton(
                  label: tr(context, '忽略', 'Ignore'),
                  onTap: _busy ? null : _dismiss,
                ),
                if (!first && !replaces)
                  VpsButton(
                    label: tr(context, '导入并使用', 'Import and use'),
                    onTap: _busy ? null : () => _import(use: true),
                  ),
                VpsButton(
                  label: _busy
                      ? tr(context, '导入中…', 'Importing…')
                      : replaces
                      ? tr(context, '替换', 'Replace')
                      : first
                      ? tr(context, '导入剪贴板中的订阅', 'Import from clipboard')
                      : tr(context, '只导入', 'Import only'),
                  filled: !first,
                  onTap: _busy ? null : _import,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Why [text] cannot be imported, or null when it holds one link.
String? vpsLinkProblem(BuildContext context, String text) {
  final value = text.trim();
  if (value.isEmpty) {
    return tr(
      context,
      '请先粘贴或输入订阅链接。',
      'Paste or type your subscription link first.',
    );
  }
  if (value.contains(RegExp(r'\s'))) {
    return tr(
      context,
      '一次只能导入一个链接。输入框里有空格或换行，请只保留一个链接。',
      'One link at a time: there is a space or a line break. Keep just one link.',
    );
  }
  if (profileUrlFromQrCodes([value]) == null) {
    return value.contains('://')
        ? tr(
            context,
            '这不是订阅链接。请检查是否复制完整。',
            'This is not a subscription link. Check it was copied in full.',
          )
        : tr(
            context,
            '链接要以 http:// 或 https:// 开头。',
            'A link starts with http:// or https://.',
          );
  }
  return null;
}

/// A box to paste or type the subscription link into, with Import and
/// "Paste from clipboard" (which only fills the box). Long links wrap, so
/// the whole link stays visible.
class VpsImportField extends ConsumerStatefulWidget {
  static bool compactLayout(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 600;

  const VpsImportField({
    super.key,
    this.onAdded,
    this.onCancel,
    this.withFile = false,
    this.replace,
  });

  /// The import is in use, or the link replaced. One that is only kept says
  /// so in a banner instead.
  final VoidCallback? onAdded;
  final VoidCallback? onCancel;
  final bool withFile;

  /// Replaces a subscription's link; answers why it failed, or null.
  final Future<String?> Function(String link)? replace;

  @override
  ConsumerState<VpsImportField> createState() => VpsImportFieldState();
}

class VpsImportFieldState extends ConsumerState<VpsImportField> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  bool _use = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final before = _controller.text;
    final link = await vpsClipboardLink();
    if (!mounted || _busy || _controller.text != before) return;
    setState(() {
      if (link == null) {
        _error = tr(
          context,
          '剪贴板里没有订阅链接。也可以直接在框里输入。',
          'No subscription link on the clipboard. You can also type it in the box.',
        );
      } else {
        _controller.text = link;
        _error = null;
      }
    });
  }

  Future<void> _import() async {
    if (_busy) return;
    final problem = vpsLinkProblem(context, _controller.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final text = _controller.text;
    final link = vpsSubscriptionLink(profileUrlFromQrCodes([text.trim()])!);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final String? error;
      var kept = false;
      if (widget.replace case final replace?) {
        error = await replace(link);
      } else {
        final result = await vpsImportLink(ref, link, use: _use);
        kept = result == VpsImportResult.kept;
        error = mounted ? vpsImportNote(context, result) : null;
      }
      if (!mounted) return;
      setState(() {
        _error = error;
        if (error == null && _controller.text == text) _controller.clear();
      });
      if (error == null && !kept) widget.onAdded?.call();
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = vpsImportNote(context, VpsImportResult.failed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFile() async {
    var result = VpsImportResult.failed;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      result = await _imported(
        ref,
        () => ref
            .read(profilesActionProvider.notifier)
            .addProfileFormFile(use: _use),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && result == VpsImportResult.added) widget.onAdded?.call();
  }

  Widget _actions({required bool compact, required List<Widget> children}) {
    if (!compact) {
      return Wrap(spacing: 10, runSpacing: 10, children: children);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        children.first,
        Row(
          spacing: 10,
          children: [
            for (final action in children.skip(1)) Expanded(child: action),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact =
        widget.withFile &&
        widget.replace == null &&
        VpsImportField.compactLayout(context);
    final current = widget.replace != null
        ? null
        : ref.watch(currentProfileProvider.select((s) => s?.realLabel));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        VpsField(
          controller: _controller,
          focusNode: _focus,
          readOnly: _busy && widget.replace != null,
          minLines: 1,
          maxLines: 4,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _import(),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          hint: compact
              ? tr(context, '订阅链接', 'Subscription link')
              : tr(
                  context,
                  '粘贴或输入订阅链接',
                  'Paste or type your subscription link',
                ),
          error: _error,
          errorMaxLines: 3,
        ),
        if (current != null)
          VpsRow(
            icon: VpsIcon.transfer,
            title: tr(context, '导入后立即使用', 'Use it right away'),
            subtitle: _use
                ? tr(
                    context,
                    '导入后改用新订阅，不再使用「$current」',
                    'Switches to the new one and leaves "$current"',
                  )
                : tr(
                    context,
                    '只导入，继续使用「$current」',
                    'Imports only; "$current" stays in use',
                  ),
            trailing: VpsSwitch(
              value: _use,
              onChanged: (v) => setState(() => _use = v),
            ),
          ),
        const SizedBox(height: 12),
        _actions(
          compact: compact,
          children: [
            VpsButton(
              label: widget.replace != null
                  ? (_busy
                        ? tr(context, '替换中…', 'Replacing…')
                        : tr(context, '替换', 'Replace'))
                  : _busy
                  ? tr(context, '导入中…', 'Importing…')
                  : tr(context, '导入', 'Import'),
              filled: true,
              stretch: compact,
              onTap: _busy ? null : _import,
            ),
            VpsButton(
              stretch: compact,
              label: compact
                  ? context.appLocalizations.paste
                  : tr(context, '从剪贴板粘贴', 'Paste from clipboard'),
              icon: VpsIcon.paste,
              onTap: _busy ? null : _paste,
            ),
            if (widget.onCancel != null)
              VpsButton(
                label: context.appLocalizations.cancel,
                onTap: _busy ? null : widget.onCancel,
              ),
            if (widget.withFile && widget.replace == null)
              VpsButton(
                stretch: compact,
                label: compact
                    ? context.appLocalizations.file
                    : tr(context, '本地文件', 'Local file'),
                icon: VpsIcon.file,
                onTap: _busy ? null : _importFile,
              ),
          ],
        ),
      ],
    );
  }
}
