// vps2vpn: a note to the admin, with the check results and the latest log,
// masked before the user sees what will go.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart' show Profile;
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/diagnose.dart';
import 'package:fl_clash/vps2vpn/feedback_unread.dart';
import 'package:fl_clash/vps2vpn/home.dart' show vpsMainGroupProvider;
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/probe_session.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart'
    show AlertDialog, InputDecoration, TextButton, TextField;
import 'package:url_launcher/url_launcher.dart';

final vpsIssuesPage = Uri.parse(
  'https://github.com/$vpsReleaseRepository/issues/new',
);

final _subPath = RegExp(r'/s/[A-Za-z0-9_-]{8,}');
final _secretPair = RegExp(
  r'''(["']?(?:password|passwd|pass|token|secret|uuid|auth|psk|private[-_]key|public[-_]key|short[-_]id)["']?\s*[:=]\s*)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s"',}&]+)''',
  caseSensitive: false,
);
final _userInfo = RegExp(
  r'([a-z][a-z0-9+.-]*://)[^/\s@]+@',
  caseSensitive: false,
);
final _authHeader = RegExp(
  r'''(["']?(?:proxy-)?authorization["']?\s*:\s*["']?)(?:basic|bearer|digest)\s+[^\s,;"'}]+''',
  caseSensitive: false,
);
final _uuid = RegExp(
  r'\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b',
);
final _ipv4 = RegExp(r'\b(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}\b');
final _ipv6 = RegExp(r'[0-9A-Fa-f]{0,4}(?::[0-9A-Fa-f]{0,4}){2,7}');
final _longToken = RegExp(
  r'(?<![\w+/=-])(?=[\w+/=-]*\d)(?=[\w+/=-]*[A-Za-z])[\w+/=-]{24,}',
);

/// Masks known credential forms. Arbitrary prose and private URLs can still
/// contain sensitive data, so producers must omit it from diagnostic logs.
String vpsMaskSecrets(String text) {
  var s = text.replaceAll(_subPath, '/s/***');
  s = s.replaceAllMapped(_userInfo, (m) => '${m[1]}***@');
  s = s.replaceAllMapped(_authHeader, (m) => '${m[1]}***');
  s = s.replaceAllMapped(_secretPair, (m) => '${m[1]}***');
  s = s.replaceAll(_uuid, '<uuid>');
  s = s.replaceAllMapped(_ipv4, (m) => '${m[1]}.${m[2]}.x.x');
  s = s.replaceAllMapped(_ipv6, (m) {
    final found = m[0]!;
    final address = InternetAddress.tryParse(found);
    if (address == null || address.type != InternetAddressType.IPv6) {
      return found;
    }
    return '${found.split(':').take(2).join(':')}:x:x';
  });
  return s.replaceAll(_longToken, '<redacted>');
}

typedef VpsFeedbackStep = ({String id, bool ok, String detail});

const _maxText = 1000;
const _maxLogBytes = 60 * 1024;

String _tailBytes(String text, int maxBytes) {
  if (utf8.encode(text).length <= maxBytes) return text;
  var cut = text.length - maxBytes;
  while (cut < text.length &&
      utf8.encode(text.substring(cut)).length > maxBytes) {
    cut += 1024;
  }
  final tail = text.substring(cut.clamp(0, text.length));
  final line = tail.indexOf('\n');
  return line < 0 ? tail : tail.substring(line + 1);
}

Map<String, Object?> vpsFeedbackBody({
  required String text,
  required Map<String, String> client,
  List<VpsFeedbackStep> steps = const [],
  String log = '',
}) {
  final note = vpsMaskSecrets(text.trim());
  final masked = _tailBytes(vpsMaskSecrets(log.trim()), _maxLogBytes);
  return {
    if (note.isNotEmpty) 'text': note,
    if (steps.isNotEmpty)
      'diagnosis': {
        'steps': [
          for (final step in steps)
            {
              'id': step.id,
              'ok': step.ok,
              'detail': vpsMaskSecrets(step.detail),
            },
        ],
      },
    if (masked.isNotEmpty) 'log': masked,
    'client': {
      for (final MapEntry(:key, :value) in client.entries)
        if (RegExp(r'^[a-z_]+$').hasMatch(key))
          key: value.length > 64 ? value.substring(0, 64) : value,
    },
  };
}

Map<String, String> vpsFeedbackClient() => {
  'version': globalState.packageInfo.version,
  'platform': switch (Platform.operatingSystem) {
    'windows' ||
    'android' ||
    'macos' ||
    'linux' ||
    'ios' => Platform.operatingSystem,
    _ => 'web',
  },
  'os': vpsMaskSecrets(Platform.operatingSystemVersion),
  'core': 'mihomo',
};

String _clockOf(DateTime at) =>
    '${'${at.hour}'.padLeft(2, '0')}:${'${at.minute}'.padLeft(2, '0')}';

List<VpsFeedbackStep> vpsFeedbackSteps(WidgetRef ref) {
  final on = ref.read(isStartProvider) && !ref.read(suspendProvider);
  final steps = <VpsFeedbackStep>[(id: 'connected', ok: on, detail: '')];
  final group = ref.read(vpsMainGroupProvider);
  if (on && group != null) {
    final delay = ref.read(
      delayProvider(proxyName: group.name, testUrl: group.testUrl),
    );
    if (delay != null && delay != 0) {
      steps.add((
        id: 'line',
        ok: delay > 0,
        detail: delay > 0 ? '$delay ms' : 'timeout',
      ));
    }
  }
  final last = vpsLastDiagnosis.value;
  // Only a recent diagnosis of this same subscription, node and Core.
  if (last != null &&
      vpsProbeStill(ref.read, last.ticket) &&
      DateTime.now().difference(last.at) < vpsDiagnosisFresh) {
    for (final MapEntry(key: leg, value: state) in last.legs.entries) {
      if (state != VpsLegState.ok && state != VpsLegState.failed) continue;
      steps.add((
        id: leg.name,
        ok: state == VpsLegState.ok,
        detail: 'checked ${_clockOf(last.at)}',
      ));
    }
  }
  return steps;
}

String vpsFeedbackLog(WidgetRef ref, {int lines = 200}) {
  final logs = ref.read(logsProvider).list;
  return [
    for (final log in logs.skip(logs.length > lines ? logs.length - lines : 0))
      '${log.dateTime} [${log.logLevel.name}] ${_feedbackLogPayload(log.payload)}',
  ].join('\n');
}

String _feedbackLogPayload(String payload) =>
    payload.startsWith('[APP] Wi-fi SSID:')
    ? '[APP] Wi-Fi name omitted from legacy log'
    : payload;

/// The note as text, for another provider's support or for an issue.
String vpsFeedbackText(Map<String, Object?> body) {
  final out = StringBuffer();
  if (body['text'] case final String text) out.writeln(text);
  out.writeln('client: ${jsonEncode(body['client'])}');
  if (body['diagnosis'] case {'steps': final List steps}) {
    for (final step in steps.cast<Map>()) {
      out.writeln(
        '${step['ok'] == true ? 'ok  ' : 'FAIL'} ${step['id']} ${step['detail']}',
      );
    }
  }
  if (body['log'] case final String log) {
    out
      ..writeln('--- log ---')
      ..writeln(log);
  }
  return out.toString().trim();
}

class VpsFeedbackDraft {
  const VpsFeedbackDraft({
    required this.base,
    required this.body,
    required this.at,
    this.refused = false,
  });

  final String base;
  final Map<String, Object?> body;
  final DateTime at;

  /// The panel answered and would not take it: kept for the user to copy or
  /// send again by hand, never retried by itself.
  final bool refused;

  String get text => '${body['text'] ?? ''}';

  VpsFeedbackDraft asRefused() =>
      VpsFeedbackDraft(base: base, body: body, at: at, refused: true);

  Map<String, Object?> toJson() => {
    'base': base,
    'body': body,
    'at': at.millisecondsSinceEpoch,
    if (refused) 'refused': true,
  };

  static VpsFeedbackDraft? fromJson(Object? json) => switch (json) {
    {'base': final String base, 'body': final Map body, 'at': final int at} =>
      VpsFeedbackDraft(
        base: base,
        body: body.cast<String, Object?>(),
        at: DateTime.fromMillisecondsSinceEpoch(at),
        refused: json['refused'] == true,
      ),
    _ => null,
  };
}

typedef VpsFeedbackPost =
    Future<VpsFeedbackAnswer> Function(Uri base, Map<String, Object?> body);

Future<String?> Function() vpsFeedbackLoad = () =>
    preferences.getVpsFeedback('Outbox');
Future<void> Function(String) vpsFeedbackSave = (value) =>
    preferences.setVpsFeedback('Outbox', value);

final _random = Random.secure();

/// A lowercase random (v4) UUID: one per note, kept with it, so a note sent
/// again after a lost answer is the same note to the panel.
String vpsFeedbackRequestId() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// At most this many notes wait, in at most this many bytes of JSON (#300).
const vpsFeedbackOutboxMax = 20;
const vpsFeedbackOutboxBytes = 1 << 20;

/// Notes that could not reach the panel, kept until it answers, and notes it
/// refused, kept until the user deals with them: what the user wrote is never
/// lost to a failed send.
class VpsFeedbackOutbox extends Notifier<List<VpsFeedbackDraft>> {
  Future<void>? _loading;
  var _flushing = false;

  @override
  List<VpsFeedbackDraft> build() => const [];

  /// One load for every caller: a second caller waits for the first instead
  /// of running ahead of what was saved.
  Future<void> _load() => _loading ??= () async {
    try {
      final raw = await vpsFeedbackLoad();
      if (raw == null || !ref.mounted) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      state = [
        for (final item in list) ?VpsFeedbackDraft.fromJson(item),
        ...state,
      ];
    } catch (_) {}
  }();

  String _encode(List<VpsFeedbackDraft> drafts) =>
      jsonEncode([for (final d in drafts) d.toJson()]);

  Future<bool> _save() async {
    try {
      await vpsFeedbackSave(_encode(state));
      return true;
    } catch (_) {
      commonPrint.log('Could not save the feedback outbox');
      return false;
    }
  }

  /// Sends [body]; when the panel cannot be reached the note is kept and goes
  /// out later with the same request_id.
  Future<VpsFeedbackAnswer> send(
    Uri base,
    Map<String, Object?> body, [
    VpsFeedbackPost? post,
  ]) async {
    await _load();
    final note = body['request_id'] is String
        ? body
        : {...body, 'request_id': vpsFeedbackRequestId()};
    final answer = await (post ?? _postFor(ref))(base, note);
    lastKept = true;
    lastFull = false;
    if (answer.outcome == VpsFeedbackOutcome.unreachable) {
      final draft = VpsFeedbackDraft(
        base: '$base',
        body: note,
        at: DateTime.now(),
      );
      final next = [...state, draft];
      if (next.length > vpsFeedbackOutboxMax ||
          utf8.encode(_encode(next)).length > vpsFeedbackOutboxBytes) {
        // Full: the user keeps the text in the dialog instead.
        lastKept = false;
        lastFull = true;
        return answer;
      }
      state = next;
      if (!await _save()) {
        // Not on disk: do not claim it is saved, and do not send it behind
        // the user's back while they still hold the text to try again.
        state = [
          for (final d in state)
            if (!identical(d, draft)) d,
        ];
        lastKept = false;
      }
    }
    return answer;
  }

  /// Whether the last unreachable [send] really kept its note on disk.
  bool lastKept = true;

  /// The last unreachable [send] found the outbox full.
  bool lastFull = false;

  /// The oldest note this panel refused, for the dialog to offer again.
  Future<VpsFeedbackDraft?> refusedFor(Uri base) async {
    await _load();
    for (final d in state) {
      if (d.refused && d.base == '$base') return d;
    }
    return null;
  }

  Future<void> discard(VpsFeedbackDraft draft) async {
    await _load();
    state = [
      for (final d in state)
        if (!identical(d, draft)) d,
    ];
    await _save();
  }

  /// This account's last notes and the admin's answers. On a panel with
  /// receipts the replies stay unread until [seen] says they were shown.
  Future<List<VpsFeedbackItem>?> replies(Uri base, {bool peek = false}) async {
    final route = await vpsPanelRoute(ref, base);
    return vpsFetchFeedback(
      base,
      proxyPort: route.port,
      proxyAuth: route.auth,
      pinnedSha256: route.pins,
      peek: peek,
    );
  }

  Future<bool> seen(
    Uri base,
    List<int> ids, {
    Map<int, DateTime> shownAt = const {},
  }) async {
    final route = await vpsPanelRoute(ref, base);
    return vpsMarkFeedbackSeen(
      base,
      ids,
      shownAt: shownAt,
      proxyPort: route.port,
      proxyAuth: route.auth,
      pinnedSha256: route.pins,
    );
  }

  /// Sends what waits, oldest first, stopping at the first that still cannot
  /// go; [told] hears each one's fate. A refused note stays, marked, for the
  /// user; it is not sent again by itself.
  Future<void> flush(
    void Function(VpsFeedbackDraft draft, VpsFeedbackAnswer answer) told, [
    VpsFeedbackPost? post,
  ]) async {
    final postOne = post ?? _postFor(ref);
    await _load();
    if (_flushing) return;
    _flushing = true;
    try {
      while (ref.mounted) {
        final draft = state.where((d) => !d.refused).firstOrNull;
        if (draft == null) return;
        final answer = await postOne(Uri.parse(draft.base), draft.body);
        if (answer.outcome == VpsFeedbackOutcome.unreachable ||
            answer.outcome == VpsFeedbackOutcome.rateLimited) {
          return;
        }
        state = [
          for (final d in state)
            if (!identical(d, draft))
              d
            else if (answer.outcome != VpsFeedbackOutcome.sent)
              d.asRefused(),
        ];
        await _save();
        told(draft, answer);
      }
    } finally {
      _flushing = false;
    }
  }
}

final vpsFeedbackOutboxProvider =
    NotifierProvider<VpsFeedbackOutbox, List<VpsFeedbackDraft>>(
      VpsFeedbackOutbox.new,
    );

VpsFeedbackPost _postFor(Ref ref) => (base, body) async {
  final route = await vpsPanelRoute(ref, base);
  return vpsPostFeedback(
    base,
    body,
    proxyPort: route.port,
    proxyAuth: route.auth,
    pinnedSha256: route.pins,
  );
};

final _unreadNotices = VpsFeedbackUnread(
  load: preferences.getVpsFeedback,
  save: preferences.setVpsFeedback,
);

/// Once the panel answers, what waits goes out; a new reply is told once.
final vpsFeedbackSyncProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  vpsSynchronizeFeedback(ref);
});

void vpsSynchronizeFeedback(Ref ref, {VpsFeedbackUnread? notices}) {
  final profile = ref.watch(currentProfileProvider);
  final result = ref.watch(vpsMemberNowProvider);
  if (result.isLoading || result.hasError) return;
  final member = result.value?.member;
  if (profile == null || member == null || !member.feedback) return;
  unawaited(
    ref.read(vpsFeedbackOutboxProvider.notifier).flush((draft, answer) {
      final context = globalState.navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      dialogs.showBanner(
        answer.outcome == VpsFeedbackOutcome.sent
            ? tr(
                context,
                '网络恢复了，之前保存的反馈已发送',
                'Back online: the note you saved has been sent',
              )
            : tr(
                context,
                '之前保存的反馈发送失败（${_why(context, answer)}），点击这里打开反馈，写的内容还在',
                'The feedback you saved could not be sent '
                    '(${_why(context, answer)}); ${vpsClick(start: false)} '
                    'to open Feedback, what you wrote is still there',
              ),
        onTap: answer.outcome == VpsFeedbackOutcome.sent
            ? null
            : () => unawaited(vpsShowFeedback()),
      );
    }),
  );
  unawaited(
    (notices ?? _unreadNotices)
        .observe(
          key: vpsFeedbackUnreadKey(profile.id, profile.url),
          unread: member.feedbackUnread,
          replies: member.feedbackReplies,
          isCurrent: () =>
              ref.mounted &&
              ref.read(currentProfileProvider)?.id == profile.id &&
              ref.read(currentProfileProvider)?.url == profile.url &&
              !ref.read(vpsMemberProvider).isLoading &&
              !ref.read(vpsMemberProvider).hasError &&
              identical(ref.read(vpsMemberNowProvider).value?.member, member),
          show: () {
            final context = globalState.navigatorKey.currentContext;
            if (context == null || !context.mounted) return false;
            dialogs.showBanner(
              tr(
                context,
                '管理员回复了你的反馈，请到「设置」→「反馈问题」查看',
                'The admin replied to your feedback; see Settings > Feedback',
              ),
            );
            return true;
          },
        )
        .catchError((Object _) {
          commonPrint.log('Could not persist the feedback notice count');
        }),
  );
}

String _why(BuildContext context, VpsFeedbackAnswer answer) =>
    switch (answer.outcome) {
      VpsFeedbackOutcome.tooLarge => tr(context, '内容太大', 'too large'),
      VpsFeedbackOutcome.featureOff => tr(
        context,
        '服务器没有开反馈',
        'feedback is off on the server',
      ),
      VpsFeedbackOutcome.linkWrong => tr(
        context,
        '订阅链接已失效',
        'the subscription link no longer works',
      ),
      _ => tr(context, '服务器不接受这条内容', 'the server refused it'),
    };

bool _canSend(Uri? base, AsyncValue<VpsMemberResult?> result) =>
    base != null &&
    !result.isLoading &&
    !result.hasError &&
    result.value?.member?.feedback == true;

bool vpsFeedbackOpen(WidgetRef ref) => _canSend(
  vpsApiBase(ref.read(currentProfileProvider)?.url ?? ''),
  ref.read(vpsMemberNowProvider),
);

Future<void> vpsShowFeedback() =>
    dialogs.showCommonDialog<void>(child: const _FeedbackDialog());

class _FeedbackDialog extends ConsumerStatefulWidget {
  const _FeedbackDialog();

  @override
  ConsumerState<_FeedbackDialog> createState() => _FeedbackDialogState();
}

class _FeedbackDialogState extends ConsumerState<_FeedbackDialog>
    with WidgetsBindingObserver {
  final _waiting = <VpsFeedbackItem, GlobalKey>{};
  final _inFlight = <VpsFeedbackItem>{};
  bool _scheduled = false;
  bool _versions = false;
  String? _notice;
  final _text = TextEditingController();
  var _withSteps = true;
  var _withLog = true;
  var _preview = false;
  var _sending = false;
  var _off = false;
  String? _error;
  Future<List<VpsFeedbackItem>?>? _replies;
  VpsFeedbackDraft? _refused;
  late final Profile? _profile;
  late final List<VpsFeedbackStep> _steps;
  late final String _log;
  bool _invalidated = false;
  Object? _source;

  Uri? get _base => vpsApiBase(_profile?.url ?? '');

  bool get _isCurrent {
    if (!mounted || _invalidated) return false;
    final current = ref.read(currentProfileProvider);
    return _profile != null &&
        current?.id == _profile.id &&
        current?.url == _profile.url &&
        identical(
          ref.read(profilesProvider.notifier).sourceIdentity(_profile.id),
          _source,
        );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _profile = ref.read(currentProfileProvider);
    if (_profile case final profile?) {
      _source = ref.read(profilesProvider.notifier).sourceIdentity(profile.id);
    }
    // The selected ID changes synchronously, including A -> B -> A before
    // derived Profile listeners rebuild. Once stale, this draft stays local.
    ref.listenManual(currentProfileIdProvider, (old, next) {
      if (next != _profile?.id && mounted) {
        setState(() => _invalidated = true);
      }
    });
    ref.listenManual(currentProfileProvider.select((p) => (p?.id, p?.url)), (
      old,
      next,
    ) {
      if (next.$1 != _profile?.id || next.$2 != _profile?.url) {
        if (mounted) setState(() => _invalidated = true);
      }
    });
    _steps = vpsFeedbackSteps(ref);
    _log = vpsFeedbackLog(ref);
    _off = !vpsFeedbackOpen(ref);
    if (_base case final base?) {
      unawaited(
        _offerRefused(ref.read(vpsFeedbackOutboxProvider.notifier), base),
      );
    }
    if (!_off) {
      _loadReplies();
    } else if (ref.read(vpsMemberNowProvider).isLoading) {
      // Sending opens once this account's member record says it may.
      late final ProviderSubscription<AsyncValue<VpsMemberResult?>> once;
      once = ref.listenManual(vpsMemberNowProvider, (_, next) {
        if (next.isLoading) return;
        once.close();
        if (!_off || !_isCurrent || !vpsFeedbackOpen(ref)) return;
        setState(() {
          _off = false;
          _loadReplies();
        });
      });
    }
  }

  void _loadReplies({bool retry = false}) {
    final base = _base;
    if (base == null || !_isCurrent || (_replies != null && !retry)) return;
    final outbox = ref.read(vpsFeedbackOutboxProvider.notifier);
    final member = ref.read(vpsMemberNowProvider).value?.member;
    final peek = member?.feedbackReceipts == true;
    _versions = member?.feedbackSeenVersions == true;
    _replies = () async {
      final items = await outbox.replies(base, peek: peek);
      if (!_isCurrent || items == null) return items;
      if (!peek) {
        ref.invalidate(vpsMemberProvider);
        return items;
      }
      for (final item in items) {
        if (item.answer.isNotEmpty &&
            item.unread != false &&
            (!_versions || item.answeredAt != null)) {
          _waiting[item] = GlobalKey();
        }
      }
      return items;
    }();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waiting.isNotEmpty) {
      _scheduleReceipts();
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void _scheduleReceipts() {
    if (_scheduled || _waiting.isEmpty) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_isCurrent ||
          ModalRoute.of(context)?.isCurrent == false ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      final shown = _waiting.keys.where(_answerVisible).toList();
      if (shown.isNotEmpty) unawaited(_markRead(shown));
    });
  }

  bool _answerVisible(VpsFeedbackItem item) {
    if (_inFlight.contains(item)) return false;
    final target = _waiting[item]?.currentContext;
    final box = target?.findRenderObject();
    if (target == null || box is! RenderBox || !box.hasSize || !box.attached) {
      return false;
    }
    final position = Scrollable.of(target).position;
    final top =
        RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset -
        position.pixels;
    final visible =
        min(top + box.size.height, position.viewportDimension) - max(top, 0.0);
    return visible > 0 &&
        visible >= min(box.size.height, position.viewportDimension) / 4;
  }

  Future<void> _markRead(List<VpsFeedbackItem> shown) async {
    final outbox = ref.read(vpsFeedbackOutboxProvider.notifier);
    _inFlight.addAll(shown);
    try {
      final ok = await outbox.seen(
        _base!,
        [for (final item in shown) item.id],
        shownAt: _versions
            ? {for (final item in shown) item.id: item.answeredAt!}
            : const {},
      );
      if (!_isCurrent || !ok) return;
    } catch (_) {
      return;
    } finally {
      _inFlight.removeAll(shown);
    }
    for (final item in shown) {
      _waiting.remove(item);
    }
    ref.invalidate(vpsMemberProvider);
  }

  Widget _replyScroll({required Widget child}) =>
      NotificationListener<Notification>(
        onNotification: (n) {
          if (n is ScrollNotification || n is ScrollMetricsNotification) {
            _scheduleReceipts();
          }
          return false;
        },
        child: VpsFadingScroll(child: child),
      );

  /// A note the panel refused earlier comes back into the box, to fix or copy.
  Future<void> _offerRefused(VpsFeedbackOutbox outbox, Uri base) async {
    final draft = await outbox.refusedFor(base);
    if (draft == null || !mounted || !_isCurrent) return;
    if (_text.text.trim().isNotEmpty) return;
    setState(() {
      _refused = draft;
      _text.text = draft.text;
      _error = tr(
        context,
        '上次发送失败，已恢复草稿。',
        'Your previous note could not be sent. Draft restored.',
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _text.dispose();
    super.dispose();
  }

  Map<String, Object?> _body() => vpsFeedbackBody(
    text: _text.text,
    client: vpsFeedbackClient(),
    steps: _withSteps ? _steps : const [],
    log: _withLog ? _log : '',
  );

  // The panel counts Unicode code points. Masking can also lengthen a short value.
  int get _noteLength {
    final text = _text.text.trim();
    final count = text.runes.length;
    return count > _maxText
        ? count
        : max(count, vpsMaskSecrets(text).runes.length);
  }

  bool get _empty =>
      _text.text.trim().isEmpty && !_withSteps && (!_withLog || _log.isEmpty);

  Future<void> _send() async {
    final base = _base;
    if (base == null ||
        _sending ||
        !_isCurrent ||
        _off ||
        _empty ||
        _noteLength > _maxText) {
      return;
    }
    final submitted = (_text.text, _withSteps, _withLog);
    setState(() {
      _sending = true;
      _notice = null;
      _error = null;
    });
    final answer = await ref
        .read(vpsFeedbackOutboxProvider.notifier)
        .send(base, _body());
    if (!mounted) return;
    setState(() => _sending = false);
    if (!_isCurrent) return;
    final refused = _refused;
    final kept = ref.read(vpsFeedbackOutboxProvider.notifier).lastKept;
    if (refused != null &&
        (answer.outcome == VpsFeedbackOutcome.sent ||
            answer.outcome == VpsFeedbackOutcome.unreachable && kept)) {
      // sent, or queued as a new note: the earlier copy is no longer needed
      _refused = null;
      unawaited(ref.read(vpsFeedbackOutboxProvider.notifier).discard(refused));
    }
    final queued = answer.outcome == VpsFeedbackOutcome.unreachable && kept;
    if ((queued || answer.outcome == VpsFeedbackOutcome.sent) &&
        submitted != (_text.text, _withSteps, _withLog)) {
      setState(() {
        _notice = queued
            ? tr(
                context,
                '上一条反馈已保存，联网后会自动发送。新修改的内容还没发送。',
                'The earlier note is queued. Your newer edits have not been sent.',
              )
            : tr(
                context,
                '上一条反馈已发送。新修改的内容还没发送。',
                'The earlier note was sent. Your newer edits have not been sent.',
              );
      });
      return;
    }
    switch (answer.outcome) {
      case VpsFeedbackOutcome.sent:
        Navigator.of(context).pop();
        dialogs.showBanner(
          tr(
            context,
            '已发送。管理员回复后会提醒你',
            'Sent. You will hear when the admin answers',
          ),
        );
      case VpsFeedbackOutcome.unreachable when !kept:
        final full = ref.read(vpsFeedbackOutboxProvider.notifier).lastFull;
        setState(
          () => _error = full
              ? tr(
                  context,
                  '现在无法连接服务器，本机等待发送的反馈也已经存满了。写的内容还在这里，可以先复制下来，稍后再点击「发送」',
                  'The server is out of reach and too many notes already '
                      'wait to be sent. What you wrote is kept here; copy it '
                      'or send again later',
                )
              : tr(
                  context,
                  '现在无法连接服务器，也没能存到本机。写的内容还在这里，稍后再点击「发送」',
                  'The server is out of reach and the note could not be saved '
                      'here. What you wrote is kept; send again later',
                ),
        );
      case VpsFeedbackOutcome.unreachable:
        Navigator.of(context).pop();
        dialogs.showBanner(
          tr(
            context,
            '现在无法连接服务器，反馈已保存，网络恢复后自动发送',
            'The server is out of reach; your note is saved and goes out '
                'once the network is back',
          ),
        );
      case VpsFeedbackOutcome.rateLimited:
        final minutes = ((answer.retryAfter?.inSeconds ?? 120) / 60).ceil();
        setState(
          () => _error = tr(
            context,
            '发得太频繁了，$minutes 分钟后可再发，写的内容还在',
            'Too many notes; try again in $minutes min. What you wrote is kept',
          ),
        );
      case VpsFeedbackOutcome.featureOff:
        setState(() {
          _off = true;
          _error = tr(
            context,
            '服务器没有开反馈，可以复制诊断信息发给管理员',
            'Feedback is off on the server; copy the details for the admin',
          );
        });
      case VpsFeedbackOutcome.tooLarge:
        setState(
          () => _error = tr(
            context,
            '内容太大，关掉「附带最近日志」再发',
            'Too large; turn off "Include the latest log" and send again',
          ),
        );
      case VpsFeedbackOutcome.linkWrong:
        setState(() {
          _off = true;
          _error = tr(
            context,
            '订阅链接已失效，发不出去；可以复制诊断信息发给管理员',
            'The subscription link no longer works; copy the details for '
                'the admin',
          );
        });
      case VpsFeedbackOutcome.rejected:
        setState(
          () => _error = tr(
            context,
            '服务器不接受这条内容，写几句话再发',
            'The server refused it; write a few words and send again',
          ),
        );
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: vpsFeedbackText(_body())));
    if (!mounted) return;
    dialogs.showBanner(
      tr(
        context,
        '诊断信息已复制（已打码），发给管理员',
        'Details copied (masked); send them to the admin',
      ),
    );
  }

  Widget _check(
    VpsPalette p,
    String label,
    bool value,
    ValueChanged<bool> on,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(child: Text(label, style: vpsText(p, size: 13))),
        VpsSwitch(value: value, onChanged: on),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    ref.watch(currentProfileProvider.select((p) => (p?.id, p?.url)));
    final current = _isCurrent;
    final count = current && !_off ? _noteLength : null;
    final tooLong = count != null && count > _maxText;
    final p = VpsPalette.of(context);
    return AlertDialog(
      title: tr(context, '反馈问题', 'Feedback'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr(context, '关闭', 'Close')),
        ),
        if (_off || !current) ...[
          TextButton(
            onPressed: () => unawaited(
              launchUrl(vpsIssuesPage, mode: LaunchMode.externalApplication),
            ),
            child: Text(tr(context, '客户端 bug', 'Client bug')),
          ),
          TextButton(
            onPressed: _copy,
            child: Text(tr(context, '复制诊断信息', 'Copy details')),
          ),
        ] else
          TextButton(
            onPressed: _sending || _empty || tooLong ? null : _send,
            child: Text(
              _sending
                  ? tr(context, '发送中…', 'Sending…')
                  : tr(context, '发送', 'Send'),
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 520),
        child: _replyScroll(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                !current && (_profile != null || _invalidated)
                    ? tr(
                        context,
                        '订阅已变更，发送已暂停。文字和打开时的诊断信息仍保留，可复制后关闭。',
                        'The subscription changed; sending is paused. Your '
                            'note and the details captured when this dialog '
                            'opened are kept. Copy them before closing.',
                      )
                    : _off
                    ? tr(
                        context,
                        '目前无法直接发送反馈。可以复制已打码的诊断信息发给管理员。客户端本身的问题也可以到 GitHub 提交。',
                        'Direct feedback is unavailable. Copy the masked '
                            'details for the admin or report a client bug on GitHub.',
                      )
                    : tr(
                        context,
                        '写下遇到的问题，管理员会看到。发送前链接、密码、完整 IP 都会打码，下方可以看到要发送的全部内容。',
                        'Say what went wrong; the admin will see it. Links, '
                            'passwords and full IPs are masked first; '
                            'everything that goes is shown below.',
                      ),
                style: vpsText(p, size: 13, color: p.soft, height: 1.5),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _text,
                minLines: 3,
                maxLines: 6,
                onChanged: (_) => setState(() => _notice = null),
                decoration: InputDecoration(
                  hintText: tr(
                    context,
                    '例如：今晚 9 点后一直无法连接，换节点也不行',
                    'E.g. no connection since 9 pm, other nodes too',
                  ),
                  counterText: count == null ? null : '$count/$_maxText',
                  errorText: tooLong
                      ? tr(
                          context,
                          '请将反馈缩短到 $_maxText 个字符以内。内容已保留。',
                          'Shorten this note to $_maxText characters. Your draft is kept.',
                        )
                      : _error,
                  errorMaxLines: 3,
                ),
              ),
              if (_notice case final notice?)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    notice,
                    style: vpsText(p, size: 13, color: p.soft),
                  ),
                ),
              _check(
                p,
                tr(context, '附带检测结果', 'Include the check results'),
                _withSteps,
                (v) => setState(() => _withSteps = v),
              ),
              _check(
                p,
                tr(context, '附带最近日志', 'Include the latest log'),
                _withLog,
                (v) => setState(() => _withLog = v),
              ),
              VpsPressable(
                onTap: () => setState(() => _preview = !_preview),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    _preview
                        ? tr(context, '收起预览', 'Hide preview')
                        : _off || !current
                        ? tr(context, '预览复制内容', 'Preview what will be copied')
                        : tr(context, '预览发送内容', 'Preview what will be sent'),
                    style: vpsText(p, size: 13, color: p.accent),
                  ),
                ),
              ),
              if (_preview)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: SingleChildScrollView(
                    child: Text(
                      vpsFeedbackText(_body()),
                      style: vpsText(
                        p,
                        size: 11.5,
                        color: p.soft,
                        tabular: true,
                      ),
                    ),
                  ),
                ),
              if (current && _replies != null)
                FutureBuilder<List<VpsFeedbackItem>?>(
                  future: _replies,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return Text(
                        tr(context, '正在加载最近的反馈…', 'Loading recent notes…'),
                        style: vpsText(p, size: 12.5, color: p.soft),
                      );
                    }
                    final items = snap.data;
                    if (items == null) {
                      return Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          Text(
                            tr(
                              context,
                              '最近的反馈加载失败',
                              'Could not load recent notes',
                            ),
                            style: vpsText(p, size: 12.5, color: p.soft),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => _loadReplies(retry: true)),
                            child: Text(tr(context, '重试', 'Try again')),
                          ),
                        ],
                      );
                    }
                    if (items.isEmpty) return const SizedBox.shrink();
                    _scheduleReceipts();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 12),
                        Text(
                          tr(context, '最近的反馈', 'Recent notes'),
                          style: vpsText(p, size: 13, weight: FontWeight.w600),
                        ),
                        for (final item in items) ...[
                          const SizedBox(height: 8),
                          if (item.text.isNotEmpty)
                            Text(
                              item.text,
                              style: vpsText(
                                p,
                                size: 12.5,
                                color: p.soft,
                                height: 1.45,
                              ),
                            ),
                          Text(
                            item.answer.isEmpty
                                ? item.done
                                      ? tr(context, '已处理', 'Done')
                                      : tr(context, '等待回复', 'Waiting')
                                : tr(
                                    context,
                                    '回复：${item.answer}',
                                    'Answer: ${item.answer}',
                                  ),
                            key: _waiting[item],
                            style: vpsText(
                              p,
                              size: 12.5,
                              color: item.answer.isEmpty ? p.soft : p.text,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

int _unread(WidgetRef ref) => ref.watch(
  vpsMemberNowProvider.select((s) => s.value?.member?.feedbackUnread ?? 0),
);

class VpsFeedbackNotice extends ConsumerWidget {
  const VpsFeedbackNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (_unread(ref) == 0) return const SizedBox.shrink();
    final p = VpsPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: VpsCard(
        highlight: true,
        padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
        child: Row(
          children: [
            VpsIconView(VpsIcon.info, size: 19, color: p.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                tr(context, '管理员回复了你的反馈', 'The admin answered your note'),
                style: vpsText(p, size: 14, weight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 12),
            VpsButton(
              label: tr(context, '查看', 'View'),
              filled: true,
              onTap: () => unawaited(vpsShowFeedback()),
            ),
          ],
        ),
      ),
    );
  }
}

class VpsFeedbackRow extends ConsumerWidget {
  const VpsFeedbackRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = VpsPalette.of(context);
    final url = ref.watch(currentProfileProvider.select((p) => p?.url));
    final base = vpsApiBase(url ?? '');
    final result = ref.watch(vpsMemberNowProvider);
    final canSend = _canSend(base, result);
    final unread = canSend ? result.value!.member!.feedbackUnread : 0;
    var waiting = 0;
    var refused = 0;
    if (base != null) {
      // Sync may not run on a cold start while the panel is unavailable.
      unawaited(ref.watch(vpsFeedbackOutboxProvider.notifier)._load());
      for (final draft in ref.watch(vpsFeedbackOutboxProvider)) {
        if (draft.base != base.toString()) continue;
        if (draft.refused) {
          refused++;
        } else {
          waiting++;
        }
      }
    }
    final subtitle = switch ((refused, waiting)) {
      (> 0, > 0) => tr(
        context,
        '$refused 条发送失败 · $waiting 条待发送',
        '$refused failed · $waiting queued',
      ),
      (> 0, _) => tr(
        context,
        '$refused 条发送失败 · 查看草稿',
        '$refused failed · View draft',
      ),
      (_, > 0) => tr(context, '$waiting 条待发送', '$waiting queued'),
      _ when unread > 0 => tr(context, '管理员回复了你', 'The admin answered you'),
      _ when canSend => tr(
        context,
        '把问题和检测结果发给管理员',
        'Send the problem and the check results to the admin',
      ),
      _ => tr(context, '复制已打码的诊断信息', 'Copy masked diagnostic details'),
    };
    return VpsRow(
      icon: VpsIcon.info,
      title: tr(context, '反馈问题', 'Feedback'),
      subtitle: subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (unread > 0)
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: p.bad, shape: BoxShape.circle),
            ),
          const SizedBox(width: 8),
          VpsIconView(VpsIcon.chevron, size: 16, color: p.muted),
        ],
      ),
      onTap: () => unawaited(vpsShowFeedback()),
    );
  }
}
