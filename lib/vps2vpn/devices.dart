// vps2vpn: the devices on one account. This device checks in while it is
// connected; the owner can remove a device, and can cut off every other one
// by moving the account to a new link.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/ui.dart' show QrCodeView;
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/notice.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart' show AlertDialog, TextButton;

enum VpsDeviceOutcome {
  ok,
  featureOff,
  notFound,
  rateLimited,
  rejected,
  unreachable,
  maybeDone,
  notSaved,
  sourceChanged,
}

/// A path under `<sub>/api/`, with a JSON body for a POST.
typedef VpsDeviceCall =
    Future<(int, String, String?)> Function(
      String path, {
      Map<String, Object?>? body,
      Map<String, String> headers,
    });

Map<String, Object?> _json(String text) {
  try {
    final json = jsonDecode(text);
    return json is Map<String, Object?> ? json : const {};
  } on FormatException {
    return const {};
  }
}

VpsDeviceOutcome vpsDeviceOutcome(int code, Map<String, Object?> body) =>
    switch (code) {
      HttpStatus.ok => VpsDeviceOutcome.ok,
      HttpStatus.serviceUnavailable when body['code'] == 'feature_off' =>
        VpsDeviceOutcome.featureOff,
      HttpStatus.notFound => VpsDeviceOutcome.notFound,
      HttpStatus.tooManyRequests => VpsDeviceOutcome.rateLimited,
      >= 400 && < 500 => VpsDeviceOutcome.rejected,
      _ => VpsDeviceOutcome.unreachable,
    };

Future<(VpsDeviceOutcome, Map<String, Object?>)> _ask(
  VpsDeviceCall call,
  String path, {
  Map<String, Object?>? body,
  Map<String, String> headers = const {},
}) async {
  try {
    final (code, text, _) = await call(path, body: body, headers: headers);
    final json = _json(text);
    return (vpsDeviceOutcome(code, json), json);
  } catch (_) {
    return (VpsDeviceOutcome.unreachable, const <String, Object?>{});
  }
}

final _uuidShape = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

String vpsNewDeviceId([Random? random]) {
  final r = random ?? Random.secure();
  final b = [for (var i = 0; i < 16; i++) r.nextInt(256)];
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final hex = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

Future<String?> Function(String key) vpsDeviceLoad = preferences.getVpsDevice;
Future<void> Function(String key, String value) vpsDeviceSave =
    preferences.setVpsDevice;

String? _deviceId;
Future<String>? _deviceIdPending;
String? _deviceIdToSave;

@visibleForTesting
void vpsResetDeviceId() {
  _deviceId = null;
  _deviceIdPending = null;
  _deviceIdToSave = null;
}

/// Made once and kept in this user's own settings, so each account on a
/// shared computer is its own device.
Future<String> vpsDeviceId() {
  if (_deviceId case final id?) return Future.value(id);
  return _deviceIdPending ??= _loadDeviceId().whenComplete(
    () => _deviceIdPending = null,
  );
}

Future<String> _loadDeviceId() async {
  if (_deviceIdToSave == null) {
    final stored = (await vpsDeviceLoad('Id'))?.toLowerCase();
    if (stored != null && _uuidShape.hasMatch(stored)) {
      return _deviceId = stored;
    }
  }
  final made = _deviceIdToSave ??= vpsNewDeviceId();
  await vpsDeviceSave('Id', made);
  _deviceIdToSave = null;
  return _deviceId = made;
}

String vpsDevicePlatform() => switch (Platform.operatingSystem) {
  'windows' ||
  'android' ||
  'macos' ||
  'linux' ||
  'ios' => Platform.operatingSystem,
  _ => 'linux',
};

String vpsDeviceName({String? host, String? platform}) {
  final os = platform ?? vpsDevicePlatform();
  var name = (host ?? _hostName()).trim();
  if (name.isEmpty || name == 'localhost') name = vpsPlatformLabel(os);
  final runes = name.runes.toList();
  return runes.length > 40 ? String.fromCharCodes(runes.take(40)) : name;
}

String _hostName() {
  try {
    return Platform.localHostname;
  } catch (_) {
    return '';
  }
}

String vpsPlatformLabel(String platform) => switch (platform) {
  'windows' => 'Windows',
  'android' => 'Android',
  'macos' => 'macOS',
  'linux' => 'Linux',
  'ios' => 'iOS',
  _ => platform,
};

Map<String, Object?> vpsCheckInBody({
  required String id,
  required String version,
  String? name,
  String? platform,
}) {
  final os = platform ?? vpsDevicePlatform();
  return {
    'device_id': id,
    'name': name ?? vpsDeviceName(platform: os),
    'platform': os,
    'version': version.length > 32 ? version.substring(0, 32) : version,
  };
}

/// One check-in: a removal marks this subscription and disconnects; the
/// owner taking it back, or turning the feature off, clears the mark. Other
/// answers (a rate limit, no network) change nothing.
Future<VpsDeviceOutcome> vpsDeviceBeat({
  required VpsDeviceCall call,
  required Map<String, Object?> body,
  required void Function(bool removed) mark,
  required FutureOr<void> Function() disconnect,
  bool Function()? isCurrent,
}) async {
  final (outcome, json) = await _ask(call, 'device', body: body);
  if (isCurrent != null && !isCurrent()) return outcome;
  switch (outcome) {
    case VpsDeviceOutcome.ok:
      if (json['ok'] != true || json['revoked'] is! bool) {
        return VpsDeviceOutcome.unreachable;
      }
      final removed = json['revoked']! as bool;
      mark(removed);
      if (removed) await disconnect();
    case VpsDeviceOutcome.featureOff:
      mark(false);
    default:
  }
  return outcome;
}

class VpsDevice {
  const VpsDevice({
    required this.id,
    required this.name,
    required this.platform,
    this.version = '',
    this.firstSeen,
    this.lastSeen,
    this.ip = '',
    this.revoked = false,
    this.thisDevice = false,
  });

  final String id;
  final String name;
  final String platform;
  final String version;
  final DateTime? firstSeen;
  final DateTime? lastSeen;
  final String ip;
  final bool revoked;
  final bool thisDevice;

  static VpsDevice? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['device_id'];
    if (id is! String || id.isEmpty || id.length > 64) return null;
    return VpsDevice(
      id: id,
      name: '${json['name'] ?? ''}',
      platform: '${json['platform'] ?? ''}',
      version: '${json['version'] ?? ''}',
      firstSeen: vpsPanelTime(json['first_seen']),
      lastSeen: vpsPanelTime(json['last_seen']),
      ip: '${json['ip'] ?? ''}',
      revoked: json['revoked'] == true,
      thisDevice: json['this_device'] == true,
    );
  }
}

typedef VpsDeviceList = ({
  VpsDeviceOutcome outcome,
  List<VpsDevice> devices,
  int onlineIps,
  int maxIps,
});

int _count(Object? v) => v is int && v >= 0 ? v : 0;

Future<VpsDeviceList> vpsListDevices(VpsDeviceCall call, String ownId) async {
  final (outcome, json) = await _ask(
    call,
    'devices',
    headers: {'X-V2V-Device': ownId},
  );
  final list = json['devices'];
  // A 200 without the list (an HTML page, `{}`) is no answer, not "none".
  final listed = outcome == VpsDeviceOutcome.ok && list is List;
  return (
    outcome: outcome == VpsDeviceOutcome.ok && !listed
        ? VpsDeviceOutcome.unreachable
        : outcome,
    devices: listed
        ? [for (final d in list) ?VpsDevice.fromJson(d)]
        : const <VpsDevice>[],
    onlineIps: _count(json['online_ips']),
    maxIps: _count(json['max_ips']),
  );
}

Future<VpsDeviceOutcome> vpsSetDeviceRemoved(
  VpsDeviceCall call,
  String id, {
  required bool removed,
}) async {
  final path =
      'devices/${Uri.encodeComponent(id)}/${removed ? 'revoke' : 'unrevoke'}';
  final (outcome, json) = await _ask(call, path, body: const {});
  return outcome == VpsDeviceOutcome.ok && json['ok'] != true
      ? VpsDeviceOutcome.unreachable
      : outcome;
}

/// The new link the panel handed out, on [base]'s own host: `sub_url` when it
/// is one, else built from `base` (`/s/<token>/`).
String? vpsKickLink(Uri base, Map<String, Object?> json, {String from = ''}) {
  bool ours(String url) {
    final api = vpsApiBase(url);
    return api != null && api.host == base.host && api.port == base.port;
  }

  final sub = json['sub_url'];
  if (sub is String && ours(sub)) return carryLinkPin(from, sub.trim());
  final path = json['base'];
  if (path is! String) return null;
  final segs = path.split('/').where((s) => s.isNotEmpty).toList();
  if (segs.length != 2 || segs[0] != 's') return null;
  final built = base.replace(pathSegments: ['s', segs[1], '']).toString();
  return ours(built) ? carryLinkPin(from, built) : null;
}

typedef VpsKickResult = ({
  VpsDeviceOutcome outcome,
  String? link,
  bool switched,
});

/// 128 random bits, base64url without padding: 22 characters.
String vpsNewRequestId([Random? random]) {
  final r = random ?? Random.secure();
  return base64Url
      .encode([for (var i = 0; i < 16; i++) r.nextInt(256)])
      .replaceAll('=', '');
}

const vpsKickReplayWindow = Duration(minutes: 10);

typedef VpsKickPending = ({
  int profileId,
  String oldUrl,
  String requestId,
  DateTime at,
  String? newUrl,
});

Future<VpsKickPending?> vpsLoadKickPending() async {
  try {
    final j = jsonDecode(await vpsDeviceLoad('Kick') ?? '');
    if (j is! Map) return null;
    final (id, url, request, at) = (
      j['profile'],
      j['url'],
      j['request'],
      j['at'],
    );
    if (id is! int || url is! String || request is! String || at is! int) {
      return null;
    }
    if (vpsApiBase(url) == null ||
        at < 0 ||
        !RegExp(r'^[A-Za-z0-9_-]{22,128}$').hasMatch(request)) {
      return null;
    }
    return (
      profileId: id,
      oldUrl: url,
      requestId: request,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      newUrl: j['new_url'] is String ? j['new_url'] as String : null,
    );
  } catch (_) {
    return null;
  }
}

Future<void> vpsSaveKickPending(VpsKickPending? p) => vpsDeviceSave(
  'Kick',
  p == null
      ? ''
      : jsonEncode({
          'profile': p.profileId,
          'url': p.oldUrl,
          'request': p.requestId,
          'at': p.at.millisecondsSinceEpoch,
          if (p.newUrl != null) 'new_url': p.newUrl,
        }),
);

/// The old link dies the moment the panel answers, so the new one is taken
/// on before it is fetched: a fetch that fails leaves this device on the new
/// link with a retry, never on the dead one. No answer is sent again with the
/// same [requestId], which the panel replays; a 404 to a resend means the
/// replay is gone.
Future<VpsKickResult> vpsKickOthers({
  required VpsDeviceCall call,
  required Uri base,
  required String ownId,
  required String requestId,
  required FutureOr<void> Function(String link) adopt,
  required Future<void> Function() refetch,
  String from = '',
  bool resumed = false,
  List<Duration> backoff = const [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
  ],
  Future<void> Function(Duration) wait = Future<void>.delayed,
}) async {
  var resent = resumed;
  VpsDeviceOutcome outcome;
  Map<String, Object?> json;
  for (var i = 0; ; i++) {
    (outcome, json) = await _ask(
      call,
      'devices/kick-others',
      body: {'device_id': ownId, 'request_id': requestId},
    );
    if (outcome == VpsDeviceOutcome.notFound && resent) {
      outcome = VpsDeviceOutcome.maybeDone;
    }
    if (outcome != VpsDeviceOutcome.unreachable || i >= backoff.length) break;
    resent = true;
    await wait(backoff[i]);
  }
  if (outcome != VpsDeviceOutcome.ok) {
    return (outcome: outcome, link: null, switched: false);
  }
  final link = vpsKickLink(base, json, from: from);
  if (link == null) {
    return (outcome: VpsDeviceOutcome.rejected, link: null, switched: false);
  }
  try {
    await adopt(link);
  } on _KickSourceChanged {
    return (
      outcome: VpsDeviceOutcome.sourceChanged,
      link: link,
      switched: false,
    );
  } catch (_) {
    return (outcome: VpsDeviceOutcome.notSaved, link: link, switched: false);
  }
  try {
    await refetch();
  } catch (_) {
    return (outcome: VpsDeviceOutcome.ok, link: link, switched: false);
  }
  return (outcome: VpsDeviceOutcome.ok, link: link, switched: true);
}

class _KickSourceChanged implements Exception {}

var _kicking = false;

/// Clearing is an explicit recovery decision and cannot race a new rotation.
Future<bool> vpsForgetKickPending(String requestId) async {
  if (_kicking) return false;
  _kicking = true;
  try {
    final pending = await vpsLoadKickPending();
    if (pending == null || pending.requestId != requestId) return false;
    await vpsSaveKickPending(null);
    return true;
  } finally {
    _kicking = false;
  }
}

Future<void> vpsShowKickRecovery({bool allowForget = false}) async {
  final pending = await vpsLoadKickPending();
  final context = globalState.navigatorKey.currentContext;
  if (pending == null || context == null || !context.mounted) return;
  final base = vpsApiBase(pending.oldUrl);
  final link = base == null
      ? null
      : vpsKickLink(base, {'sub_url': pending.newUrl}, from: pending.oldUrl);
  if (link != null) {
    await dialogs.showQrCode(
      title: tr(
        context,
        '上次设备下线操作的新链接',
        'New link from the earlier device sign-out',
      ),
      data: shareableLink(link),
      message: tr(
        context,
        '这是上次设备下线操作返回的链接。订阅被删除或改过时不会自动覆盖；可复制并手动导入。',
        'This link belongs to the earlier sign-out. Deleted or changed subscriptions are not overwritten. Copy and import it if needed.',
      ),
    );
  }
  if (!allowForget || !context.mounted) return;
  final forget = await dialogs.showMessage(
    title: tr(context, '清除这条恢复记录？', 'Clear this recovery record?'),
    message: TextSpan(
      text: link == null
          ? tr(
              context,
              '上次操作可能已经在服务器完成，本机还没有新链接。请先到会员中心取回可用订阅；清除记录后不会再重试上次请求。',
              'The earlier operation may have completed on the server, but this device has no new link. Recover a working subscription from the member center first. Clearing stops retries of the earlier request.',
            )
          : tr(
              context,
              '请先保存或导入刚才的新链接。清除后，本机将不再保留这条恢复记录。',
              'Save or import the new link first. Clearing removes this device’s recovery copy.',
            ),
    ),
    confirmText: tr(context, '已完成恢复，清除', 'Recovered; clear record'),
    destructive: true,
  );
  if (forget == true) {
    try {
      await vpsForgetKickPending(pending.requestId);
    } catch (_) {
      if (context.mounted) {
        dialogs.showBanner(_outcomeText(context, VpsDeviceOutcome.notSaved));
      }
    }
  }
}

Future<VpsKickResult?> vpsRunKick({
  required VpsDeviceCall call,
  required Profile profile,
  required Future<Profile?> Function(String link) adopt,
  required Future<void> Function(Profile moved) update,
  VpsKickPending? resume,
  Future<void> Function(Duration) wait = Future<void>.delayed,
}) async {
  final base = vpsApiBase(profile.url);
  if (base == null || _kicking) return null;
  _kicking = true;
  try {
    final kept = resume ?? await vpsLoadKickPending();
    if (kept != null &&
        (kept.profileId != profile.id ||
            (profile.url != kept.oldUrl && profile.url != kept.newUrl))) {
      return (
        outcome: VpsDeviceOutcome.sourceChanged,
        link: null,
        switched: false,
      );
    }
    var pending =
        kept ??
        (
          profileId: profile.id,
          oldUrl: profile.url,
          requestId: vpsNewRequestId(),
          at: DateTime.now(),
          newUrl: null,
        );
    String ownId;
    try {
      await vpsSaveKickPending(pending);
      ownId = await vpsDeviceId();
    } catch (_) {
      return (
        outcome: VpsDeviceOutcome.notSaved,
        link: pending.newUrl,
        switched: false,
      );
    }
    Profile? moved;
    Future<void> receive(String link) async {
      pending = (
        profileId: pending.profileId,
        oldUrl: pending.oldUrl,
        requestId: pending.requestId,
        at: pending.at,
        newUrl: link,
      );
      await vpsSaveKickPending(pending);
      moved = await adopt(link);
      if (moved == null) throw _KickSourceChanged();
    }

    VpsKickResult result;
    if (pending.newUrl case final link?) {
      if (vpsKickLink(vpsApiBase(pending.oldUrl)!, {
            'sub_url': link,
          }, from: pending.oldUrl) !=
          link) {
        return (
          outcome: VpsDeviceOutcome.rejected,
          link: null,
          switched: false,
        );
      }
      try {
        await receive(link);
        var fetched = false;
        try {
          await update(moved!);
          fetched = true;
        } catch (_) {}
        result = (outcome: VpsDeviceOutcome.ok, link: link, switched: fetched);
      } on _KickSourceChanged {
        result = (
          outcome: VpsDeviceOutcome.sourceChanged,
          link: link,
          switched: false,
        );
      } catch (_) {
        result = (
          outcome: VpsDeviceOutcome.notSaved,
          link: link,
          switched: false,
        );
      }
    } else {
      result = await vpsKickOthers(
        call: call,
        base: vpsApiBase(pending.oldUrl)!,
        from: pending.oldUrl,
        ownId: ownId,
        requestId: pending.requestId,
        resumed: kept != null,
        wait: wait,
        adopt: receive,
        refetch: () => update(moved!),
      );
    }
    if (result.outcome != VpsDeviceOutcome.unreachable &&
        result.outcome != VpsDeviceOutcome.notSaved &&
        result.outcome != VpsDeviceOutcome.sourceChanged) {
      await vpsSaveKickPending(null).catchError((_) {});
    }
    return result;
  } finally {
    _kicking = false;
  }
}

/// A sign-out cut short by a restart or a dead network goes on by itself.
final _shownKickRecovery = <String>{};

String vpsKickExpiredText(BuildContext context) => tr(
  context,
  '上次「让其他设备下线」没有收到结果，订阅链接可能已经换了。如果现在无法连接，请在会员中心查看新链接，或向账号所有者要新链接。',
  'The earlier "sign out other devices" got no answer, and the subscription '
      'link may have changed. If you cannot connect now, find the new link '
      'in the member center or ask the account owner for it.',
);

final vpsKickResumeProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  ref.watch(isStartProvider);
  final calls = ref.read(vpsDeviceCallsProvider);
  final owner = ref.read(profilesProvider.notifier);
  final actions = ref.read(profilesActionProvider.notifier);
  unawaited(
    () async {
      final pending = await vpsLoadKickPending();
      if (pending == null || !ref.mounted) return;
      final profile = ref.read(profilesProvider).getProfile(pending.profileId);
      final base = vpsApiBase(pending.oldUrl);
      if (base == null) return;
      var link = pending.newUrl;
      if (profile != null &&
          (profile.url == pending.oldUrl || profile.url == pending.newUrl)) {
        if (link == null &&
            DateTime.now().difference(pending.at) > vpsKickReplayWindow) {
          // The panel no longer replays the answer: say so once, instead of
          // keeping a record nothing can finish (#289).
          final context = globalState.navigatorKey.currentContext;
          if (context == null || !context.mounted) return;
          dialogs.showBanner(vpsKickExpiredText(context));
          await vpsSaveKickPending(null);
          return;
        }
        final source = owner.sourceIdentity(profile.id);
        final result = await vpsRunKick(
          call: calls(base),
          profile: profile,
          resume: pending,
          adopt: (url) => source == null
              ? Future.value(null)
              : owner.adoptUrl(
                  id: profile.id,
                  source: source,
                  oldUrl: profile.url,
                  newUrl: url,
                ),
          update: actions.refreshProfileSource,
        );
        link = result?.link ?? link;
      }
      final context = globalState.navigatorKey.currentContext;
      if (link == null ||
          context == null ||
          !context.mounted ||
          !_shownKickRecovery.add(pending.requestId)) {
        return;
      }
      // Successful adoption clears the record; its link still belongs in the
      // completion notice. Conflicts keep a separate, explicitly owned record.
      await dialogs.showQrCode(
        title: tr(
          context,
          '上次设备下线操作的新链接',
          'New link from the earlier device sign-out',
        ),
        data: shareableLink(link),
        message: tr(
          context,
          '这是上次操作返回的新链接，请妥善保存。订阅被删除或改过时不会自动覆盖，可手动导入。',
          'Keep this new link from the earlier operation. Deleted or changed subscriptions are not overwritten; import it manually if needed.',
        ),
      );
    }().catchError((Object _) {}),
  );
});

Future<String?> Function() vpsRemovedLoad = () => vpsDeviceLoad('Removed');
Future<void> Function(String) vpsRemovedSave = (value) =>
    vpsDeviceSave('Removed', value);

/// Subscriptions (by profile id) whose owner removed this device.
class VpsRemoved extends Notifier<Set<int>> {
  var _loaded = false;
  final _changes = <int, bool>{};
  var _writing = Future<void>.value();

  @override
  Set<int> build() {
    unawaited(_load());
    return const {};
  }

  Future<void> _load() async {
    try {
      final raw = await vpsRemovedLoad();
      if (raw == null || !ref.mounted) return;
      final list = jsonDecode(raw);
      if (list is List) {
        final restored = list.whereType<int>().toSet();
        for (final entry in _changes.entries) {
          entry.value ? restored.add(entry.key) : restored.remove(entry.key);
        }
        state = restored;
      }
    } catch (_) {
    } finally {
      if (ref.mounted) {
        _loaded = true;
        if (_changes.isNotEmpty) _save();
        _changes.clear();
      }
    }
  }

  void mark(int profileId, bool removed) {
    if (!_loaded) _changes[profileId] = removed;
    if (state.contains(profileId) == removed) return;
    state = removed ? {...state, profileId} : ({...state}..remove(profileId));
    if (_loaded) _save();
  }

  void _save() {
    final value = jsonEncode(state.toList());
    _writing = _writing.then((_) => vpsRemovedSave(value)).catchError((_) {});
  }
}

final vpsRemovedProvider = NotifierProvider<VpsRemoved, Set<int>>(
  VpsRemoved.new,
);

VpsDeviceCall vpsDeviceCallFor(Ref ref, Uri base) =>
    (path, {body, headers = const {}}) async {
      final route = await vpsPanelRoute(ref, base);
      return vpsPanelCall(
        base.resolve(path),
        body: body,
        headers: headers,
        proxyPort: route.port,
        proxyAuth: route.auth,
        pinnedSha256: route.pins,
      );
    };

/// For widgets: panel calls made through a provider that stays alive.
final vpsDeviceCallsProvider = Provider<VpsDeviceCall Function(Uri base)>(
  (ref) =>
      (base) => vpsDeviceCallFor(ref, base),
);

// By subscription and link: a link edited in place is a new panel (#301).
final _beatAt = <(int, String), DateTime>{};

/// On connect and every 30 minutes while connected, on our own panel with
/// the feature on.
final vpsDeviceSyncProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  final on = ref.watch(isStartProvider) && !ref.watch(suspendProvider);
  final feature = ref.watch(
    vpsMemberNowProvider.select((s) => s.value?.member?.devices ?? false),
  );
  final profile = ref.watch(
    currentProfileProvider.select(
      (p) => p == null || p.type != ProfileType.url ? null : (p.id, p.url),
    ),
  );
  if (!on || !feature || profile == null) return;
  final (profileId, url) = profile;
  final base = vpsApiBase(url);
  if (base == null) return;
  final call = vpsDeviceCallFor(ref, base);
  final removed = ref.read(vpsRemovedProvider.notifier);
  Future<void> beat() async {
    final last = _beatAt[profile];
    final now = DateTime.now();
    if (last != null && now.difference(last) < const Duration(seconds: 10)) {
      return;
    }
    _beatAt[profile] = now;
    String id;
    try {
      id = await vpsDeviceId();
    } catch (_) {
      return;
    }
    if (!ref.mounted) return;
    var told = false;
    await vpsDeviceBeat(
      call: call,
      body: vpsCheckInBody(id: id, version: globalState.packageInfo.version),
      mark: (r) {
        told = r && !ref.read(vpsRemovedProvider).contains(profileId);
        removed.mark(profileId, r);
      },
      isCurrent: () => ref.mounted,
      disconnect: () async {
        if (!ref.mounted || !ref.read(isStartProvider)) return;
        await globalState.safeRun(
          () => ref.read(setupActionProvider.notifier).setRunning(false),
        );
      },
    );
    if (told) vpsRemovedDismissed.value = null;
  }

  unawaited(beat());
  final timer = Timer.periodic(
    const Duration(minutes: 30),
    (_) => unawaited(beat()),
  );
  ref.onDispose(timer.cancel);
});

/// The panel says device management is off: a removal marked earlier no
/// longer stands, and no check-in is sent that could clear it (#297).
final vpsDeviceFeatureOffProvider = Provider.autoDispose<void>((ref) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  final profile = ref.watch(
    currentProfileProvider.select(
      (p) => p == null || p.type != ProfileType.url ? null : (p.id, p.url),
    ),
  );
  final off = ref.watch(
    vpsMemberNowProvider.select(
      (s) => !s.isLoading && !s.hasError && s.value?.member?.devices == false,
    ),
  );
  if (profile == null || !off) return;
  final (profileId, url) = profile;
  if (!ref.watch(vpsRemovedProvider.select((s) => s.contains(profileId)))) {
    return;
  }
  scheduleMicrotask(() {
    if (!ref.mounted) return;
    final now = ref.read(currentProfileProvider);
    final member = ref.read(vpsMemberProvider);
    if (now?.id != profileId ||
        now?.url != url ||
        member.isLoading ||
        member.hasError ||
        member.value?.member?.devices != false) {
      return;
    }
    ref.read(vpsRemovedProvider.notifier).mark(profileId, false);
  });
});

String vpsRemovedText(BuildContext context) =>
    tr(context, '此设备已被账号所有者移除', 'This device was removed by the account owner');

/// The profile whose removed notice was closed with ×.
final vpsRemovedDismissed = ValueNotifier<int?>(null);

String _ago(BuildContext context, DateTime? at) {
  if (at == null) return '';
  final d = DateTime.now().difference(at);
  if (d.inMinutes < 2) return tr(context, '刚刚', 'just now');
  if (d.inHours < 1) {
    return tr(context, '${d.inMinutes} 分钟前', '${d.inMinutes} min ago');
  }
  if (d.inDays < 1) {
    return tr(context, '${d.inHours} 小时前', '${d.inHours} h ago');
  }
  return tr(context, '${d.inDays} 天前', '${d.inDays} d ago');
}

String _outcomeText(
  BuildContext context,
  VpsDeviceOutcome outcome,
) => switch (outcome) {
  VpsDeviceOutcome.ok => '',
  VpsDeviceOutcome.notSaved => tr(
    context,
    '新链接尚未保存到订阅，请保留这份链接并检查本机存储后重试。',
    'The new link was not saved to the subscription. Keep a copy and check local storage before retrying.',
  ),
  VpsDeviceOutcome.sourceChanged => tr(
    context,
    '订阅已删除或变更，没有覆盖当前配置。若有返回的新链接，请保留并手动导入。',
    'The subscription was deleted or changed and was not overwritten. Keep and manually import any returned new link.',
  ),
  VpsDeviceOutcome.featureOff => tr(
    context,
    '账号所有者没有开启设备管理',
    'The account owner has device management off',
  ),
  VpsDeviceOutcome.notFound => tr(
    context,
    '找不到这台设备或订阅链接已失效',
    'No such device, or the subscription link no longer works',
  ),
  VpsDeviceOutcome.rateLimited => tr(
    context,
    '操作太频繁了，过一会儿再试',
    'Too many tries; wait a while and try again',
  ),
  VpsDeviceOutcome.rejected => tr(
    context,
    '服务器没有接受这个操作',
    'The server refused it',
  ),
  VpsDeviceOutcome.unreachable => tr(
    context,
    '现在无法连接服务器，请稍后再试',
    'The server is out of reach; try again later',
  ),
  VpsDeviceOutcome.maybeDone => tr(
    context,
    '可能已经生效，请到会员中心查看新链接',
    'It may have gone through; look for the new link in the member center',
  ),
};

Future<void> _copyRestoreNote(BuildContext context) async {
  String id;
  try {
    id = await vpsDeviceId();
  } catch (_) {
    if (context.mounted) {
      dialogs.showBanner(_outcomeText(context, VpsDeviceOutcome.notSaved));
    }
    return;
  }
  if (!context.mounted) return;
  final name = vpsDeviceName();
  await Clipboard.setData(
    ClipboardData(
      text: tr(
        context,
        '请在 vps2vpn 面板的设备管理里恢复这台设备：$name（${vpsPlatformLabel(vpsDevicePlatform())}，${id.substring(0, 8)}）',
        'Please restore this device under Devices in the vps2vpn panel: '
            '$name (${vpsPlatformLabel(vpsDevicePlatform())}, '
            '${id.substring(0, 8)})',
      ),
    ),
  );
  if (!context.mounted) return;
  dialogs.showBanner(
    tr(
      context,
      '已复制，请发给账号所有者恢复此设备',
      'Copied; send it to the account owner to restore this device',
    ),
  );
}

class _DeviceRemovedKey extends ValueKey<(int, String)> {
  const _DeviceRemovedKey(int id, String url) : super((id, url));

  @override
  String toString() => '[DeviceRemovedNotice profile ${value.$1}]';
}

class VpsDeviceRemovedNotice extends ConsumerWidget {
  const VpsDeviceRemovedNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(currentProfileProvider);
    if (profile == null ||
        !ref.watch(vpsRemovedProvider).contains(profile.id)) {
      return const SizedBox.shrink();
    }
    return _DeviceRemovedNotice(
      key: _DeviceRemovedKey(profile.id, profile.url),
      profile: profile,
    );
  }
}

class _DeviceRemovedNotice extends ConsumerStatefulWidget {
  const _DeviceRemovedNotice({required this.profile, super.key});

  final Profile profile;

  @override
  ConsumerState<_DeviceRemovedNotice> createState() =>
      _DeviceRemovedNoticeState();
}

class _DeviceRemovedNoticeState extends ConsumerState<_DeviceRemovedNotice> {
  var _checking = false;
  String? _error;

  bool _isCurrent() {
    if (!mounted) return false;
    final profile = ref.read(currentProfileProvider);
    final member = ref.read(vpsMemberProvider);
    return profile?.id == widget.profile.id &&
        profile?.url == widget.profile.url &&
        !member.isLoading &&
        !member.hasError &&
        member.value?.member != null &&
        ref.read(vpsRemovedProvider).contains(widget.profile.id);
  }

  Future<void> _recheck() async {
    if (_checking || !_isCurrent()) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final base = vpsApiBase(widget.profile.url);
      if (base == null) throw StateError('Device API unavailable');
      final call = ref.read(vpsDeviceCallsProvider)(base);
      final id = await vpsDeviceId();
      if (!_isCurrent()) return;
      final outcome = await vpsDeviceBeat(
        call: call,
        body: vpsCheckInBody(id: id, version: globalState.packageInfo.version),
        mark: (removed) => ref
            .read(vpsRemovedProvider.notifier)
            .mark(widget.profile.id, removed),
        disconnect: () {},
        isCurrent: _isCurrent,
      );
      if (!_isCurrent()) return;
      setState(() {
        _error = outcome == VpsDeviceOutcome.ok
            ? tr(
                context,
                '账号所有者尚未恢复此设备，请联系账号所有者后重试',
                'This device is still removed. Ask the account owner to '
                    'restore it, then check again',
              )
            : _outcomeText(context, outcome);
      });
    } catch (_) {
      if (_isCurrent()) {
        setState(() {
          _error = tr(
            context,
            '未能确认设备状态，请稍后重试',
            'Could not confirm the device status. Try again later',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final p = VpsPalette.of(context);
    final member = ref.watch(vpsMemberNowProvider);
    final canCheck =
        vpsApiBase(profile.url) != null &&
        !member.isLoading &&
        !member.hasError &&
        member.value?.member != null;
    return ValueListenableBuilder<int?>(
      valueListenable: vpsRemovedDismissed,
      builder: (context, dismissed, child) =>
          dismissed == profile.id ? const SizedBox.shrink() : child!,
      child: VpsNotice(
        color: p.bad,
        lines: [
          vpsRemovedText(context),
          canCheck
              ? tr(
                  context,
                  '这个订阅在本机已停用。账号所有者恢复后，点击「重新检查」即可再次连接。'
                      '如果你就是账号所有者，请在会员中心或管理面板的设备列表里点击「恢复」。',
                  'This subscription is off here. After the account owner '
                      'restores it, ${vpsClick()} "Check again" to enable '
                      'connecting again. If that\'s you, ${vpsClick()} '
                      '"Restore" in the device list of the member center '
                      'or admin panel.',
                )
              : tr(
                  context,
                  '这个订阅在本机已停用，请先联系账号所有者恢复设备。'
                      '连接到网络、重新获取账号信息后，可在这里检查恢复状态。',
                  'This subscription is off here. Ask the account owner '
                      'to restore this device. Once online and account '
                      'information is available, you can check its status here.',
                ),
          ?_error,
        ],
        actions: [
          if (canCheck)
            VpsButton(
              label: _checking
                  ? tr(context, '检查中…', 'Checking…')
                  : tr(context, '重新检查', 'Check again'),
              filled: true,
              onTap: _checking ? null : () => unawaited(_recheck()),
            ),
          VpsButton(
            label: tr(context, '复制求助信息', 'Copy a note for the owner'),
            onTap: () => unawaited(_copyRestoreNote(context)),
          ),
          VpsButton(
            label: tr(context, '移除这个订阅', 'Remove this subscription'),
            onTap: () => unawaited(_removeProfile(ref, profile.id)),
          ),
        ],
        onDismiss: () => vpsRemovedDismissed.value = profile.id,
      ),
    );
  }
}

Future<void> _removeProfile(WidgetRef ref, int profileId) async {
  final context = globalState.navigatorKey.currentContext;
  if (context == null || !await vpsAskRemoveProfile(context)) return;
  await ref.read(profilesActionProvider.notifier).deleteProfile(profileId);
  ref.read(vpsRemovedProvider.notifier).mark(profileId, false);
}

Future<bool> vpsAskRemoveProfile(BuildContext context) async =>
    await dialogs.showMessage(
      title: tr(context, '移除这个订阅？', 'Remove this subscription?'),
      message: TextSpan(
        text: tr(
          context,
          '只删除本机上的这个订阅，账号不受影响。',
          'Only this device forgets the subscription; the account is not '
              'affected.',
        ),
      ),
      confirmText: tr(context, '移除', 'Remove'),
      destructive: true,
    ) ==
    true;

/// [sample] stands in for the panel's answer in screenshots.
Future<void> vpsShowDevices({
  bool confirmKick = false,
  VpsDeviceList? sample,
}) => dialogs.showCommonDialog<void>(
  child: _DevicesDialog(confirmKick: confirmKick, sample: sample),
);

class VpsDevicesRow extends ConsumerWidget {
  const VpsDevicesRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feature = ref.watch(
      vpsMemberNowProvider.select((s) => s.value?.member?.devices ?? false),
    );
    final id = ref.watch(currentProfileProvider.select((p) => p?.id));
    if (!feature || id == null) return const SizedBox.shrink();
    final removed = ref.watch(vpsRemovedProvider).contains(id);
    final p = VpsPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: VpsCard(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
        child: VpsRow(
          icon: VpsIcon.shield,
          title: tr(context, '设备管理', 'Devices'),
          subtitle: removed
              ? vpsRemovedText(context)
              : tr(
                  context,
                  '看看哪些设备在用这个账号，移除不认识的',
                  'See which devices use this account; remove strangers',
                ),
          trailing: VpsIconView(VpsIcon.chevron, size: 16, color: p.muted),
          onTap: () => unawaited(vpsShowDevices()),
        ),
      ),
    );
  }
}

class _DevicesDialog extends ConsumerStatefulWidget {
  const _DevicesDialog({this.confirmKick = false, this.sample});

  final bool confirmKick;
  final VpsDeviceList? sample;

  @override
  ConsumerState<_DevicesDialog> createState() => _DevicesDialogState();
}

class _DevicesDialogState extends ConsumerState<_DevicesDialog> {
  Future<VpsDeviceList>? _list;
  var _busy = false;
  var _listed = false;
  late var _confirming = widget.confirmKick;
  String? _error;
  VpsKickResult? _kicked;
  late final Profile? _profile;
  Object? _source;
  String? _adoptingLink;
  bool _invalidated = false;
  bool _hasRecovery = false;

  bool get _isCurrent =>
      mounted &&
      !_invalidated &&
      (widget.sample != null ||
          (_profile != null &&
              ref.read(currentProfileProvider)?.id == _profile.id &&
              identical(
                ref.read(profilesProvider.notifier).sourceIdentity(_profile.id),
                _source,
              )));

  VpsDeviceCall? _call() {
    if (!_isCurrent) return null;
    final base = vpsApiBase(_kicked?.link ?? _profile?.url ?? '');
    return base == null ? null : ref.read(vpsDeviceCallsProvider)(base);
  }

  @override
  void initState() {
    super.initState();
    _profile = ref.read(currentProfileProvider);
    if (_profile case final profile?) {
      _source = ref.read(profilesProvider.notifier).sourceIdentity(profile.id);
    }
    // Observe the mutable source directly: a derived Profile provider may
    // coalesce A -> B -> A within one frame and hide the intermediate switch.
    ref.listenManual(currentProfileIdProvider, (old, next) {
      if (widget.sample == null && next != _profile?.id && mounted) {
        setState(() => _invalidated = true);
      }
    });
    ref.listenManual(currentProfileProvider.select((p) => (p?.id, p?.url)), (
      old,
      next,
    ) {
      if (widget.sample != null) return;
      if (next.$1 != _profile?.id ||
          (next.$2 != _profile?.url && next.$2 != _adoptingLink)) {
        if (mounted) setState(() => _invalidated = true);
      }
    });
    _reload();
    unawaited(_loadRecovery());
  }

  Future<void> _loadRecovery() async {
    final pending = await vpsLoadKickPending();
    if (mounted) setState(() => _hasRecovery = pending != null);
  }

  void _reload() {
    if (!_isCurrent) return;
    if (widget.sample case final sample?) {
      _list = Future.value(sample);
      _listed = true;
      return;
    }
    final call = _call();
    if (call == null) return;
    final list = _list = vpsDeviceId()
        .then((id) => vpsListDevices(call, id))
        .catchError(
          (Object _) => (
            outcome: VpsDeviceOutcome.notSaved,
            devices: <VpsDevice>[],
            onlineIps: 0,
            maxIps: 0,
          ),
        );
    _listed = false;
    unawaited(
      list.then((l) {
        if (mounted && _list == list) {
          setState(() => _listed = l.outcome == VpsDeviceOutcome.ok);
        }
      }),
    );
  }

  Future<void> _run(Future<String?> Function() action) async {
    if (_busy || !_isCurrent) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final error = await action();
      if (!_isCurrent) return;
      setState(() {
        _error = error;
        _reload();
      });
    } catch (_) {
      if (_isCurrent) {
        setState(
          () => _error = _outcomeText(context, VpsDeviceOutcome.notSaved),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      await _loadRecovery();
    }
  }

  Future<void> _setRemoved(VpsDevice device, bool removed) => _run(() async {
    final call = _call();
    if (call == null) return null;
    final outcome = await vpsSetDeviceRemoved(
      call,
      device.id,
      removed: removed,
    );
    if (!mounted || outcome == VpsDeviceOutcome.ok) return null;
    return _outcomeText(context, outcome);
  });

  Future<void> _kick() async {
    setState(() => _confirming = false);
    await _run(() async {
      final profile = _profile;
      final base = vpsApiBase(profile?.url ?? '');
      if (profile == null || base == null) return null;
      final owner = ref.read(profilesProvider.notifier);
      final source = _source;
      final result = await vpsRunKick(
        call: ref.read(vpsDeviceCallsProvider)(base),
        profile: profile,
        adopt: (link) async {
          if (source == null) return null;
          _adoptingLink = link;
          final moved = await owner.adoptUrl(
            id: profile.id,
            source: source,
            oldUrl: profile.url,
            newUrl: link,
          );
          if (mounted && moved != null) {
            _source = ref
                .read(profilesProvider.notifier)
                .sourceIdentity(profile.id);
          }
          return moved;
        },
        update: ref.read(profilesActionProvider.notifier).refreshProfileSource,
      );
      if (!mounted || result == null) return null;
      if (result.link != null) {
        setState(() => _kicked = result);
        return null;
      }
      if (result.outcome == VpsDeviceOutcome.unreachable) {
        return tr(
          context,
          '没收到服务器的回答。10 分钟内重新连接或重开软件时会自动接着发，不会再换一次链接',
          'No answer from the server. It is sent again by itself when you '
              'reconnect or reopen the app within 10 minutes, without a '
              'second new link',
        );
      }
      return _outcomeText(context, result.outcome);
    });
  }

  Future<void> _retry() => _run(() async {
    final profile = ref.read(profilesProvider).getProfile(_profile?.id ?? -1);
    if (profile == null || profile.url != _kicked?.link) return null;
    try {
      await ref
          .read(profilesActionProvider.notifier)
          .refreshProfileSource(profile);
    } catch (_) {
      if (!mounted) return null;
      return _outcomeText(context, VpsDeviceOutcome.unreachable);
    }
    if (mounted && _kicked != null) {
      setState(
        () => _kicked = (
          outcome: VpsDeviceOutcome.ok,
          link: _kicked!.link,
          switched: true,
        ),
      );
    }
    return null;
  });

  Widget _kickedView(VpsPalette p, VpsKickResult kicked) {
    final link = shareableLink(kicked.link!);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          kicked.outcome != VpsDeviceOutcome.ok
              ? _outcomeText(context, kicked.outcome)
              : kicked.switched
              ? tr(
                  context,
                  '其他设备都已下线，本机已换上新链接。其他设备如需继续使用，请重新导入新链接。',
                  'Every other device is signed out and this one is on the '
                      'new link. Import the new link on any device you still '
                      'use.',
                )
              : tr(
                  context,
                  '其他设备都已下线，本机已换上新链接，但新订阅还没下载下来（网络不通）。请点击「重试」。',
                  'Every other device is signed out and this one is on the '
                      'new link, but the new subscription has not downloaded '
                      'yet (no network). ${vpsClick(start: true)} '
                      '"Retry".',
                ),
          style: vpsText(p, size: 13, color: p.soft, height: 1.5),
        ),
        if (QrCodeView.fits(link)) ...[
          const SizedBox(height: 12),
          Center(child: QrCodeView(data: link, size: 200)),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            if (!kicked.switched && kicked.outcome == VpsDeviceOutcome.ok)
              VpsButton(
                label: tr(context, '重试', 'Retry'),
                filled: true,
                onTap: _busy ? null : () => unawaited(_retry()),
              ),
            VpsButton(
              label: tr(context, '复制新链接', 'Copy the new link'),
              onTap: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (!mounted) return;
                dialogs.showBanner(tr(context, '新链接已复制', 'New link copied'));
              },
            ),
            VpsButton(
              label: tr(context, '显示二维码', 'Show QR code'),
              onTap: () => unawaited(
                dialogs.showQrCode(
                  title: tr(context, '新链接', 'New link'),
                  data: link,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _deviceRow(VpsPalette p, VpsDevice d) {
    final meta = [
      vpsPlatformLabel(d.platform),
      if (d.version.isNotEmpty) d.version.replaceFirst(RegExp('^v'), ''),
      if (d.ip.isNotEmpty) d.ip,
    ].where((s) => s.isNotEmpty).join(' · ');
    final seen = _ago(context, d.lastSeen);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Opacity(
              opacity: d.revoked ? 0.55 : 1,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [
                      d.name.isEmpty ? vpsPlatformLabel(d.platform) : d.name,
                      if (d.thisDevice) tr(context, '（本机）', ' (this device)'),
                      if (d.revoked) tr(context, '（已移除）', ' (removed)'),
                    ].join(),
                    style: vpsText(p, size: 14, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: vpsText(p, size: 12, color: p.muted),
                  ),
                  if (seen.isNotEmpty)
                    Text(seen, style: vpsText(p, size: 12, color: p.muted)),
                ],
              ),
            ),
          ),
          if (!d.thisDevice)
            VpsButton(
              label: d.revoked
                  ? tr(context, '恢复', 'Restore')
                  : tr(context, '移除', 'Remove'),
              onTap: _busy ? null : () => unawaited(_setRemoved(d, !d.revoked)),
            ),
        ],
      ),
    );
  }

  Widget _skeleton(VpsPalette p) {
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(
        color: p.track,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(height / 2),
        ),
      ),
    );
    return Semantics(
      label: tr(context, '正在读取', 'Loading'),
      child: VpsBreathe(
        active: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final width in const [150.0, 120.0, 170.0])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          bar(width, 14),
                          const SizedBox(height: 6),
                          bar(width + 60, 10),
                        ],
                      ),
                    ),
                    bar(52, 30),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    final kicked = _kicked;
    if (_confirming && kicked == null && _isCurrent) {
      return AlertDialog(
        title: tr(context, '让其他设备下线？', 'Sign out other devices?'),
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => setState(() => _confirming = false),
            child: Text(tr(context, '取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => unawaited(_kick()),
            child: Text(tr(context, '下线', 'Sign out')),
          ),
        ],
        child: Text(
          tr(
            context,
            '其他设备（包括手机上的其他软件）会立即断开，需要重新导入新链接才能继续使用。',
            'Every other device, other apps on phones included, disconnects '
                'at once and needs the new link imported to keep working.',
          ),
        ),
      );
    }
    return AlertDialog(
      title: tr(context, '设备管理', 'Devices'),
      destructive: kicked == null,
      actions: [
        if (_hasRecovery)
          TextButton(
            onPressed: _busy
                ? null
                : () async {
                    await vpsShowKickRecovery(allowForget: true);
                    await _loadRecovery();
                  },
            child: Text(tr(context, '恢复上次操作', 'Recover earlier sign-out')),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr(context, '关闭', 'Close')),
        ),
        if (kicked == null && _isCurrent)
          TextButton(
            onPressed: _busy || !_listed
                ? null
                : () => setState(() => _confirming = true),
            child: Text(tr(context, '让其他设备下线', 'Sign out other devices')),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 520),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) ...[
                Text(_error!, style: vpsText(p, size: 13, color: p.bad)),
                const SizedBox(height: 8),
              ],
              if (kicked != null)
                _kickedView(p, kicked)
              else if (!_isCurrent)
                Text(
                  tr(
                    context,
                    '订阅已变更，请关闭后重新打开设备管理。',
                    'The subscription changed. Close and reopen Devices.',
                  ),
                )
              else
                FutureBuilder<VpsDeviceList>(
                  future: _list,
                  builder: (context, snap) {
                    final list = snap.data;
                    if (list == null) return _skeleton(p);
                    if (list.outcome != VpsDeviceOutcome.ok) {
                      return Text(
                        _outcomeText(context, list.outcome),
                        style: vpsText(p, size: 13, color: p.soft),
                      );
                    }
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (list.maxIps > 0)
                          Text(
                            tr(
                              context,
                              '同时在线 ${list.onlineIps} / 上限 ${list.maxIps}',
                              'Online now ${list.onlineIps} / limit ${list.maxIps}',
                            ),
                            style: vpsText(p, size: 13, color: p.soft).copyWith(
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        for (final d in list.devices) _deviceRow(p, d),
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
