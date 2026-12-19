// vps2vpn member API: the panel the subscription comes from also answers
//   GET  <sub>/api/me      account, usage, expiry, server-side AI check
//   POST <sub>/api/report  "this line keeps failing / works again"
//   POST <sub>/api/feedback, GET <sub>/api/feedback   a note to the admin
// where <sub> is the imported link https://host:port/s/<token> without its
// query. The token in the path is the only credential.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/http.dart';
import 'package:fl_clash/common/path.dart';
import 'package:fl_clash/common/pinned_link.dart';
import 'package:fl_clash/common/yaml.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/flags.dart';
import 'package:fl_clash/vps2vpn/line_watch.dart';
import 'package:fl_clash/vps2vpn/node_status.dart';
import 'package:fl_clash/vps2vpn/update_signing.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

export 'line_watch.dart' show VpsLineHealth;

final _token = RegExp(r'^[A-Za-z0-9_-]{16,64}$');

/// `<sub>/api/` for a vps2vpn subscription link, else null.
Uri? vpsApiBase(String subUrl) {
  final uri = Uri.tryParse(subUrl.trim());
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    return null;
  }
  final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  String? token;
  if (segs.length == 2 && segs[0] == 's') {
    token = segs[1];
  } else if (segs.length == 2 && segs[0] == 'sub') {
    token = _legacyClash.firstMatch(segs[1])?.group(1);
  }
  if (token == null || !_token.hasMatch(token)) return null;
  // The member API is served over HTTPS only, on the same host and port,
  // even when the subscription itself is a plain-HTTP link.
  return Uri(
    scheme: 'https',
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    pathSegments: ['s', token, 'api', ''],
  );
}

// An imported old panel's Clash links, served under the same token.
final _legacyClash = RegExp(r'^(.+?)(?:\.ipv4)?\.yaml$');

/// The member centre for a vps2vpn subscription link, else null: the panel
/// serves it at `<sub>/` over HTTPS (asking for more data, inviting a
/// friend). The token in the path signs the member in.
Uri? vpsMemberPage(String subUrl) {
  final base = vpsApiBase(subUrl);
  if (base == null) return null;
  return base.replace(pathSegments: [...base.pathSegments.take(2), '']);
}

/// Where a link to import comes from, for the "import?" question: only the
/// host of a web address, never its path, which holds the subscription's
/// secret. Null for anything else (share links and the like).
String? vpsLinkSource(String link) {
  final uri = Uri.tryParse(link.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri.host;
}

/// [link] when it is an http(s) address on this PC, written as 127.0.0.1 or
/// ::1 (a hosts file can point "localhost" elsewhere), else null.
String? vpsLoopbackLink(String? link) {
  final host = link == null ? null : vpsLinkSource(link);
  const loopback = {'127.0.0.1', '::1'};
  return host != null && loopback.contains(host) ? link!.trim() : null;
}

/// [link] as a subscription: the member centre's own address (`<sub>/`, or
/// `<sub>/index.html`, as copied from the browser) is turned back into the
/// subscription `<sub>`, keeping scheme, port and query. Anything else is
/// returned unchanged.
String vpsSubscriptionLink(String link) {
  final uri = Uri.tryParse(link.trim());
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    return link;
  }
  final segs = uri.pathSegments;
  // The subscription itself with a page anchor (`<sub>#invites`, copied
  // from the member centre's address bar): the anchor is no part of it.
  if (segs.length == 2 &&
      segs[0] == 's' &&
      _token.hasMatch(segs[1]) &&
      uri.hasFragment &&
      linkPin(link) == null) {
    return uri.removeFragment().toString();
  }
  final page =
      segs.length == 3 &&
      segs[0] == 's' &&
      _token.hasMatch(segs[1]) &&
      (segs[2].isEmpty || segs[2] == 'index.html');
  if (!page) return link;
  final sub = uri.replace(pathSegments: segs.take(2));
  return (linkPin(link) == null ? sub.removeFragment() : sub).toString();
}

// Dart DateTime supports at most +/- 8,640,000,000,000,000 ms from epoch.
// Convert only finite in-range *seconds* from remote panel JSON. One corrupt
// optional timestamp must not make the entire member response unusable.
const _maxPanelEpochSeconds = 8640000000000;

DateTime? vpsPanelTime(Object? value) => _panelTimestamp(value);

DateTime? _panelTimestamp(Object? value) {
  if (value is! num ||
      !value.isFinite ||
      value <= 0 ||
      value > _maxPanelEpochSeconds) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch(value.toInt() * 1000);
}

/// A day in the panel's time zone; a null [date] is "never".
class VpsDay {
  const VpsDay(this.date);

  final DateTime? date;
}

final _isoDay = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

VpsDay? _panelDay(Object? value) {
  if (value is! String) return null;
  if (value.isEmpty) return const VpsDay(null);
  final m = _isoDay.firstMatch(value);
  if (m == null) return null;
  final (y, mo, d) = (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  final date = DateTime(y, mo, d);
  return date.month == mo && date.day == d ? VpsDay(date) : null;
}

/// What the server itself sees when it opens the AI sites.
class VpsAiStatus {
  const VpsAiStatus({
    required this.summary,
    this.place,
    this.at,
    this.sites = const {},
  });

  final String summary;
  final String? place;
  final DateTime? at;

  /// claude, claude_api, chatgpt, gemini → ok | blocked | unreachable | unknown
  final Map<String, String> sites;

  static VpsAiStatus? fromJson(Object? json) {
    if (json is! Map) return null;
    final sites = json['sites'];
    return VpsAiStatus(
      summary: '${json['summary'] ?? ''}',
      place: json['place'] is String ? json['place'] as String : null,
      at: _panelTimestamp(json['at']),
      sites: sites is Map
          ? {for (final e in sites.entries) '${e.key}': '${e.value}'}
          : const {},
    );
  }
}

/// A newer client the owner published on the panel (optional).
class VpsClientRelease {
  const VpsClientRelease({
    required this.version,
    required this.url,
    this.notes,
    this.files = const {},
    this.versions = const {},
  });

  final String version;

  /// What "download" opens when there is no file for this platform.
  final Uri url;
  final String? notes;

  /// Platform (windows, android, macos, linux) → installer on the panel.
  final Map<String, Uri> files;

  final Map<String, String> versions;

  static Uri? _web(Object? v) {
    final u = Uri.tryParse('${v ?? ''}');
    return u != null && u.isScheme('https') ? u : null;
  }

  static final _leadingV = RegExp(r'^[vV]+');
  static final _installerOs = RegExp(r'-(windows|android|macos|linux)(?:-|\.)');

  static VpsClientRelease? fromJson(Object? json) {
    if (json is! Map) return null;
    final version = '${json['version'] ?? ''}'.trim().replaceFirst(
      _leadingV,
      '',
    );
    final raw = json['files'];
    final rawVersions = json['versions'];
    final files = <String, Uri>{
      if (raw is Map)
        for (final e in raw.entries) '${e.key}'.toLowerCase(): ?_web(e.value),
    };
    final url = _web(json['url']) ?? files.values.firstOrNull;
    if (version.isEmpty || url == null) return null;
    final notes = json['notes'];
    return VpsClientRelease(
      version: version,
      url: url,
      notes: notes is String && notes.trim().isNotEmpty ? notes.trim() : null,
      files: files,
      versions: rawVersions is Map
          ? {
              for (final e in rawVersions.entries)
                if (e.key is String)
                  (e.key as String).toLowerCase(): e.value is String
                      ? (e.value as String).trim().replaceFirst(_leadingV, '')
                      : '',
            }
          : const {},
    );
  }

  /// The signed installer to fetch for [platform]: the panel's file for it,
  /// else [url] when that is itself a versioned installer built for
  /// [platform] (a panel that only names one link). Null when there is none.
  Uri? installerFor(String platform) {
    final candidate = files[platform] ?? url;
    final name = _lastSegment(candidate).toLowerCase();
    // Check the filename, not just the map key or a later OS-like substring.
    final actualOs = _installerOs.firstMatch(name)?.group(1);
    final actualVersion = vpsUpdateFileVersion(name);
    return actualOs == platform &&
            actualVersion != null &&
            (!versions.containsKey(platform) ||
                versions[platform] == actualVersion)
        ? candidate
        : null;
  }

  /// A platform may retain an older build than the panel's global version.
  VpsClientRelease? forPlatform(String platform) {
    final installer = installerFor(platform);
    if (installer == null) {
      if (pageFor(platform) == null || files.containsKey(platform)) return null;
      return this;
    }
    final actualVersion = vpsUpdateFileVersion(
      _lastSegment(installer).toLowerCase(),
    )!;
    return VpsClientRelease(
      version: actualVersion,
      url: url,
      notes: actualVersion == version ? notes : null,
      files: {platform: installer},
      versions: {platform: actualVersion},
    );
  }

  /// The page the browser opens when there is no installer for [platform]:
  /// [url], unless that is an installer for another platform (which this
  /// device cannot use, so there is nothing to open).
  Uri? pageFor(String platform) {
    if (installerFor(platform) != null) return null;
    return vpsUpdateFileVersion(_lastSegment(url).toLowerCase()) == null
        ? url
        : null;
  }

  static String _lastSegment(Uri u) =>
      u.pathSegments.isEmpty ? '' : u.pathSegments.last;

  /// True when this release is newer than [current]; false when either
  /// version is not plain numbers.
  bool newerThan(String current) => vpsVersionNewer(version, current);
}

/// True when version [a] is newer than [b]; false when either is not plain
/// numbers (a build suffix after `+` is ignored).
bool vpsVersionNewer(String a, String b) {
  List<int>? parse(String v) {
    final parts = v.split('+').first.split('.');
    final nums = parts.map(int.tryParse).toList();
    return nums.contains(null) ? null : nums.cast<int>();
  }

  final x = parse(a);
  final y = parse(b);
  if (x == null || y == null) return false;
  final n = math.max(x.length, y.length);
  for (var i = 0; i < n; i++) {
    final p = i < x.length ? x[i] : 0;
    final q = i < y.length ? y[i] : 0;
    if (p != q) return p > q;
  }
  return false;
}

/// The downloaded installer is not a signed, newer release: it was deleted.
class VpsUpdateRejected implements Exception {
  const VpsUpdateRejected(this.reason);

  /// unsigned | badSignature | notNewer
  final String reason;

  @override
  String toString() => 'VpsUpdateRejected($reason)';
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class VpsMember {
  const VpsMember({
    required this.name,
    required this.enabled,
    this.disabledReason,
    this.usedUp = 0,
    this.usedDown = 0,
    this.quotaGb = 0,
    bool? unlimited,
    this.expireAt,
    this.expireDay,
    this.expireAfterDays = 0,
    this.nextResetDay,
    this.nodes,
    this.feedback = false,
    this.feedbackReceipts = false,
    this.feedbackSeenVersions = false,
    this.feedbackUnread = 0,
    this.feedbackReplies,
    this.devices = false,
    this.requests = false,
    this.configVersion,
    this.ai,
    this.client,
    this.throttled = false,
    this.limitMbps = 0,
  }) : unlimited = unlimited ?? (quotaGb <= 0);

  final String name;
  final bool enabled;

  /// quota | expired | manual | devices; null when enabled
  final String? disabledReason;
  final int usedUp;
  final int usedDown;

  /// Effective quota in GiB after sharing; see [unlimited] for whether the
  /// member has an unlimited plan (quota_eff can be 0 even on a capped plan).
  final double quotaGb;
  final bool unlimited;
  final DateTime? expireAt;

  final VpsDay? expireDay;
  final int expireAfterDays;
  final VpsDay? nextResetDay;

  /// Null unless the panel has `features.node_status` on.
  final List<VpsNodeStatus>? nodes;
  final bool feedback;

  /// The panel takes a request_id on a note and marks replies read only when
  /// told they were shown (server 0.2.55+).
  final bool feedbackReceipts;

  /// feedback/seen takes `{"id", "answered_at"}`, so only the reply that was
  /// shown becomes read, not a newer one written meanwhile (server #329).
  final bool feedbackSeenVersions;
  final int feedbackUnread;

  /// The unread replies as "id:answered_at"; null on panels without it.
  final List<String>? feedbackReplies;
  final bool devices;

  /// The member may ask for more data on the member centre (server 0.2.57+
  /// `features.requests`); false on older and other panels.
  final bool requests;

  /// Changes whenever this account's subscription would; null on other panels.
  final String? configVersion;
  final VpsAiStatus? ai;
  final VpsClientRelease? client;

  final bool throttled;
  final double limitMbps;

  int get used => usedUp + usedDown;

  static const _maxExactInteger = 9007199254740991;

  /// Null when the quota cannot be represented by a portable byte counter.
  int? get quotaBytes {
    if (!quotaGb.isFinite) return null;
    if (quotaGb <= 0) return 0;
    final bytes = quotaGb * 1024 * 1024 * 1024;
    if (!bytes.isFinite || bytes > _maxExactInteger) return null;
    return bytes.round();
  }

  // Network JSON is untrusted: malformed/non-finite counters are ignored.
  // Keep converted integers in the portable exact-integer range.
  static int _int(Object? v) =>
      v is num && v.isFinite && v >= 0 && v <= _maxExactInteger ? v.toInt() : 0;

  factory VpsMember.fromJson(Map<String, Object?> json) {
    final expire = _panelTimestamp(json['expire_at']);
    final rawQuotaGb = json['quota_gb'];
    final unlimited =
        rawQuotaGb is! num || !rawQuotaGb.isFinite || rawQuotaGb <= 0;
    final quota = json['quota_eff'] ?? rawQuotaGb;
    return VpsMember(
      name: '${json['name'] ?? ''}',
      enabled: json['enabled'] != false,
      disabledReason: switch (json['disabled_reason']) {
        final String r when r.isNotEmpty => r,
        _ => null,
      },
      usedUp: _int(json['used_up']),
      usedDown: _int(json['used_down']),
      quotaGb: quota is num && quota.isFinite ? quota.toDouble() : 0,
      unlimited: unlimited,
      expireAt: expire,
      expireDay: _panelDay(json['expire_day']),
      expireAfterDays: switch (json['expire_after_days']) {
        final int days when days >= 1 && days <= 3650 => days,
        _ => 0,
      },
      nextResetDay: _panelDay(json['next_reset_day']),
      nodes: switch ((json['features'], json['nodes'])) {
        (final Map features, final List nodes)
            when features['node_status'] == true =>
          [
            for (final node in nodes)
              ?VpsNodeStatus.fromJson(node, at: _panelTimestamp),
          ],
        _ => null,
      },
      feedback: switch (json['features']) {
        final Map features => features['feedback'] == true,
        _ => false,
      },
      feedbackReceipts: switch (json['features']) {
        final Map features => features['feedback_receipts'] == true,
        _ => false,
      },
      feedbackSeenVersions: switch (json['features']) {
        final Map features => features['feedback_seen_versions'] == true,
        _ => false,
      },
      feedbackUnread: _int(json['feedback_unread']),
      feedbackReplies: switch (json['feedback_replies']) {
        final List list => [
          for (final reply in list)
            if (reply is String && _feedbackReplyKey.hasMatch(reply)) reply,
        ],
        _ => null,
      },
      devices: switch (json['features']) {
        final Map features => features['devices'] == true,
        _ => false,
      },
      requests: switch (json['features']) {
        final Map features => features['requests'] == true,
        _ => false,
      },
      configVersion: switch (json['config_version']) {
        final String v when _configVersionHex.hasMatch(v) => v.toLowerCase(),
        _ => null,
      },
      ai: VpsAiStatus.fromJson(json['ai']),
      client: VpsClientRelease.fromJson(json['client']),
      throttled: json['throttled'] == true,
      limitMbps: switch (json['limit_mbps']) {
        final num v when v.isFinite && v > 0 => v.toDouble(),
        _ => 0,
      },
    );
  }
}

final _feedbackReplyKey = RegExp(r'^\d{1,19}:\d{1,19}$');
final _configVersionHex = RegExp(r'^[0-9a-fA-F]{1,64}$');

/// [member] when the panel answered; [linkChanged] when it said the token
/// is unknown (rotated or removed), so the user has to import the new link.
enum VpsPanelProblem { unavailable, httpsRequired, unreachable }

class VpsMemberResult {
  const VpsMemberResult({
    this.member,
    this.linkChanged = false,
    this.problem,
    this.owner,
  });

  final VpsMember? member;
  final bool linkChanged;
  final VpsPanelProblem? problem;

  /// The subscription (id, link) this answer is for; null when unknown.
  final (int?, String)? owner;

  VpsMemberResult ownedBy((int?, String) owner) => VpsMemberResult(
    member: member,
    linkChanged: linkChanged,
    problem: problem,
    owner: owner,
  );

  static VpsMemberResult fromResponse(Uri base, int code, String text) {
    Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      json = null;
    }
    if (json is Map && json['service'] == 'vps2vpn') {
      if (base.isScheme('https') &&
          code == HttpStatus.unauthorized &&
          json['error'] == 'token_invalid') {
        return const VpsMemberResult(linkChanged: true);
      }
      if (code == HttpStatus.upgradeRequired &&
          json['error'] == 'https_required') {
        return const VpsMemberResult(problem: VpsPanelProblem.httpsRequired);
      }
    }
    // The panel answers an unknown token with a plain 404 (no JSON, so the
    // panel cannot be fingerprinted). Over verified HTTPS that means the
    // link was rotated or removed.
    if (base.isScheme('https') && code == HttpStatus.notFound) {
      return const VpsMemberResult(linkChanged: true);
    }
    if (code == HttpStatus.ok &&
        json is Map<String, Object?> &&
        json['name'] is String &&
        json['enabled'] is bool) {
      return VpsMemberResult(member: VpsMember.fromJson(json));
    }
    return VpsMemberResult(
      problem: code == HttpStatus.notFound || code == HttpStatus.ok
          ? VpsPanelProblem.unavailable
          : VpsPanelProblem.unreachable,
    );
  }
}

class VpsRequestScope {
  final _clients = <HttpClient>{};
  bool _closed = false;

  bool get closed => _closed;

  void attach(HttpClient client) {
    if (_closed) {
      client.close(force: true);
      throw const HttpException('Panel request cancelled');
    }
    _clients.add(client);
  }

  void detach(HttpClient client) => _clients.remove(client);

  void close() {
    _closed = true;
    final clients = [..._clients];
    _clients.clear();
    for (final client in clients) {
      client.close(force: true);
    }
  }
}

const _maxPanelResponseBytes = 256 * 1024;
const _maxPinProfileBytes = 2 << 20;
final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

(int, DateTime?, String)? _pinCacheKey;
Set<String> _pinCacheValue = const {};

String _normHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[') && h.endsWith(']') && h.length > 2) {
    h = h.substring(1, h.length - 1);
  }
  return h;
}

/// One host, whatever its case or IPv6 brackets.
bool vpsSameHost(String a, String b) => _normHost(a) == _normHost(b);

/// Same host and same effective port: the panel's pins vouch for the panel's
/// own listener, not for another service on that machine.
bool vpsSameOrigin(Uri a, Uri b) =>
    a.scheme == b.scheme && vpsSameHost(a.host, b.host) && a.port == b.port;

String? _normFingerprint(Object? value) {
  if (value is! String) return null;
  final clean = value.trim().replaceAll(':', '').toLowerCase();
  return _sha256Hex.hasMatch(clean) ? clean : null;
}

void _collectPin(
  Map<dynamic, dynamic> def,
  String targetHost,
  Set<String> out,
) {
  if (_normHost('${def['server'] ?? ''}') != targetHost) return;
  final fp = _normFingerprint(def['fingerprint']);
  if (fp != null) out.add(fp);
}

/// The certificate pins a subscription gives for the panel at [host]: its own
/// `x-vps2vpn-pin` (vps2vpn 0.2.13+; a REALITY-only or disabled account's
/// subscription has no Hysteria2/TUIC entry to carry one) and those of its
/// entries on that host.
@visibleForTesting
Set<String> vpsPinsFromProfile(String text, String host) {
  final targetHost = _normHost(host);
  final pins = <String>{};
  final Object? doc;
  try {
    doc = loadPlainYaml(text);
  } catch (_) {
    return pins;
  }
  if (doc is! Map) return pins;
  final own = _normFingerprint(doc['x-vps2vpn-pin']);
  if (own != null) pins.add(own);
  final proxies = doc['proxies'];
  if (proxies is List) {
    for (final item in proxies) {
      if (item is Map) _collectPin(item, targetHost, pins);
    }
  }
  return pins;
}

Future<Set<String>> _pinnedFromProfileFile(
  int? profileId,
  DateTime? updatedAt,
  String host,
) async {
  if (profileId == null || Platform.environment.containsKey('FLUTTER_TEST')) {
    return const {};
  }
  final targetHost = _normHost(host);
  if (targetHost.isEmpty) return const {};
  final key = (profileId, updatedAt, targetHost);
  if (_pinCacheKey == key) return _pinCacheValue;
  final Set<String> pins;
  try {
    final path = await appPath.getProfilePath(profileId.toString());
    final file = File(path);
    pins = await file.exists() && await file.length() <= _maxPinProfileBytes
        ? vpsPinsFromProfile(await file.readAsString(), targetHost)
        : const {};
  } catch (_) {
    // A read that failed (the file being rewritten, say) is not cached: the
    // next request reads it again instead of going without pins until the
    // profile next updates.
    return const {};
  }
  final result = Set<String>.unmodifiable(pins);
  _pinCacheKey = key;
  _pinCacheValue = result;
  return result;
}

@visibleForTesting
Future<bool?> Function(int? profileId) vpsProfileFromPanel = (id) async {
  if (id == null || Platform.environment.containsKey('FLUTTER_TEST')) {
    return null;
  }
  try {
    final file = File(await appPath.getProfilePath(id.toString()));
    if (!await file.exists()) return null;
    final head = await file
        .openRead(0, 64)
        .fold<List<int>>([], (all, chunk) => all..addAll(chunk));
    return vpsPanelProfileHead(utf8.decode(head, allowMalformed: true));
  } catch (_) {
    return null;
  }
};

bool vpsPanelProfileHead(String head) =>
    head.replaceFirst('\uFEFF', '').startsWith('# vps2vpn ');

/// Another provider's link shaped like ours: its 404 is not "link replaced".
VpsMemberResult? vpsPanelAnswer(VpsMemberResult? result, {bool? ours}) =>
    ours == false && result?.member == null ? null : result;

Future<Set<String>> _pinnedFromCore(Ref ref, String host) async {
  if (ref.read(coreStatusProvider) != CoreStatus.connected) return const {};
  final targetHost = _normHost(host);
  if (targetHost.isEmpty) return const {};
  final core = ref.read(coreHandlerProvider);
  final groups = ref.read(groupsProvider);
  final seen = <String>{};
  final pins = <String>{};
  for (final group in groups) {
    for (final proxy in group.all) {
      if (!seen.add(proxy.name)) continue;
      try {
        final def = await core.getProxyDefinition(proxy.name);
        if (!ref.mounted) return const {};
        if (def != null) _collectPin(def, targetHost, pins);
      } catch (_) {}
    }
  }
  return pins;
}

/// The import link's pin wins: the subscription text came over the channel
/// its own pins would vouch for.
Future<Set<String>> _pinnedSha256ForProfile(
  Ref ref,
  int? profileId,
  DateTime? updatedAt,
  String url,
  String host,
) async {
  if (linkPin(url) case final pin?) return {pin};
  final pins = await _pinnedFromProfileFile(profileId, updatedAt, host);
  if (pins.isNotEmpty || !ref.mounted) return pins;
  return _pinnedFromCore(ref, host);
}

Future<String> _readBoundedUtf8(
  Stream<List<int>> stream, {
  int maxBytes = _maxPanelResponseBytes,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (builder.length + chunk.length > maxBytes) {
      throw const HttpException('Panel response too large');
    }
    builder.add(chunk);
  }
  return utf8.decode(builder.takeBytes(), allowMalformed: true);
}

HttpClient _client({
  int? proxyPort,
  String? proxyAuth,
  Uri? base,
  Set<String> pinnedSha256 = const {},
}) {
  final normalizedPins = pinnedSha256.isEmpty
      ? const <String>{}
      : {
          for (final p in pinnedSha256)
            p.trim().replaceAll(':', '').toLowerCase(),
        };
  final c = HttpClient()
    ..badCertificateCallback = (cert, host, port) {
      if (normalizedPins.isEmpty || base == null) return false;
      final expectedPort = base.hasPort ? base.port : 443;
      if (_normHost(host) != _normHost(base.host) || port != expectedPort) {
        return false;
      }
      final digest = sha256.convert(cert.der).toString().toLowerCase();
      return normalizedPins.contains(digest);
    }
    ..connectionTimeout = const Duration(seconds: 6)
    ..idleTimeout = const Duration(seconds: 2);
  // Dart sends the proxy string's user:pass verbatim (it never
  // percent-decodes it), and only that reaches an HTTPS tunnel. What the string
  // cannot carry goes in as credentials, which plain HTTP still answers with.
  var userInfo = '';
  final colon = proxyAuth?.indexOf(':') ?? -1;
  if (proxyPort != null && proxyAuth != null && colon > 0) {
    final user = proxyAuth.substring(0, colon);
    final pass = proxyAuth.substring(colon + 1);
    final raw = FlClashHttpOverrides.pacUserInfo(user, pass);
    if (raw != null) {
      userInfo = '$raw@';
    } else {
      c.addProxyCredentials(
        localhost,
        proxyPort,
        'Basic',
        HttpClientBasicCredentials(user, pass),
      );
    }
  }
  c.findProxy = (_) =>
      proxyPort == null ? 'DIRECT' : 'PROXY ${userInfo}127.0.0.1:$proxyPort';
  return c;
}

/// The route that last got an answer from each panel: true when it was our
/// own proxy. Where the panel's address is blocked on this network, every
/// call would otherwise wait out a direct timeout first.
final _panelViaProxy = <String, bool>{};

String _panelKey(Uri url) =>
    '${url.scheme}://${_normHost(url.host)}:${url.hasPort ? url.port : 443}';

/// The order to try: the route that answered last first, direct when none
/// has yet. Both are still tried.
@visibleForTesting
List<int?> vpsPanelRoutes(Uri url, int? proxyPort) {
  if (proxyPort == null) return const [null];
  return _panelViaProxy[_panelKey(url)] == true
      ? [proxyPort, null]
      : [null, proxyPort];
}

@visibleForTesting
void vpsPanelRouteAnswered(Uri url, {required bool viaProxy}) =>
    _panelViaProxy[_panelKey(url)] = viaProxy;

@visibleForTesting
void vpsForgetPanelRoutes() => _panelViaProxy.clear();

Future<(int, String)> _send(
  Uri url, {
  Map<String, Object?>? body,
  int? proxyPort,
  String? proxyAuth,
  VpsRequestScope? scope,
  Set<String> pinnedSha256 = const {},
  void Function(HttpHeaders headers)? onHeaders,
  Map<String, String> headers = const {},
}) async {
  final client = _client(
    proxyPort: proxyPort,
    proxyAuth: proxyAuth,
    base: url,
    pinnedSha256: pinnedSha256,
  );
  try {
    scope?.attach(client);
    final req = body == null
        ? await client.getUrl(url).timeout(const Duration(seconds: 10))
        : await client.postUrl(url).timeout(const Duration(seconds: 10));
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) {
      // A fixed length, not chunked: the panel's server cannot read chunks.
      final bytes = utf8.encode(jsonEncode(body));
      req.headers
        ..set('X-V2V', '1')
        ..contentType = ContentType.json
        ..contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close().timeout(const Duration(seconds: 10));
    // A gateway error is the proxy's (or a front's) word, not the panel's.
    if (res.statusCode != HttpStatus.badGateway &&
        res.statusCode != HttpStatus.gatewayTimeout) {
      vpsPanelRouteAnswered(url, viaProxy: proxyPort != null);
    }
    onHeaders?.call(res.headers);
    final text = await _readBoundedUtf8(
      res,
    ).timeout(const Duration(seconds: 10));
    return (res.statusCode, text);
  } finally {
    scope?.detach(client);
    client.close(force: true);
  }
}

/// Direct first, through our own proxy when direct fails and [proxyPort] is
/// given; after that, whichever of the two answered last ([vpsPanelRoutes]).
Future<VpsMemberResult?> fetchMember(
  Uri base, {
  int? proxyPort,
  String? proxyAuth,
  VpsRequestScope? scope,
  Set<String> pinnedSha256 = const {},
}) async {
  VpsMemberResult? result;
  var sawHandshake = false;
  var sawOtherError = false;
  for (final port in vpsPanelRoutes(base, proxyPort)) {
    if (scope?.closed == true) return null;
    try {
      final (code, text) = await _send(
        base.resolve('me?part=client'),
        proxyPort: port,
        proxyAuth: port == null ? null : proxyAuth,
        scope: scope,
        pinnedSha256: pinnedSha256,
      );
      if (scope?.closed == true) return null;
      result = VpsMemberResult.fromResponse(base, code, text);
      if (result.member != null ||
          result.linkChanged ||
          result.problem == VpsPanelProblem.httpsRequired) {
        return result;
      }
    } on HandshakeException {
      sawHandshake = true;
    } catch (_) {
      sawOtherError = true;
    }
  }
  if (scope?.closed == true) return null;
  if (result != null) return result;
  if (sawHandshake && !sawOtherError) {
    return const VpsMemberResult(problem: VpsPanelProblem.httpsRequired);
  }
  return const VpsMemberResult(problem: VpsPanelProblem.unreachable);
}

/// Direct first. When the panel cannot be reached directly (its server's
/// address blocked on this network, say) and [proxyPort] is given, through our
/// own proxy, whose fallback groups have already left the line that is down.
Future<bool> reportLine(
  Uri base, {
  required String line,
  required bool ok,
  required String host,
  int? proxyPort,
  String? proxyAuth,
  VpsRequestScope? scope,
  Set<String> pinnedSha256 = const {},
}) async {
  for (final port in vpsPanelRoutes(base, proxyPort)) {
    if (scope?.closed == true) return false;
    try {
      final (code, text) = await _send(
        base.resolve('report'),
        body: {'line': line, 'ok': ok, 'host': host},
        proxyPort: port,
        proxyAuth: port == null ? null : proxyAuth,
        scope: scope,
        pinnedSha256: pinnedSha256,
      );
      // The panel answered: another route would get the same answer.
      if (scope?.closed == true || code != HttpStatus.ok) return false;
      final answer = jsonDecode(text);
      return answer is Map && answer['ok'] == true;
    } catch (_) {}
  }
  return false;
}

enum VpsFeedbackOutcome {
  sent,
  rateLimited,
  tooLarge,
  rejected,
  featureOff,
  linkWrong,
  unreachable,
}

typedef VpsFeedbackAnswer = ({
  VpsFeedbackOutcome outcome,
  int? id,
  Duration? retryAfter,
});

VpsFeedbackAnswer vpsFeedbackAnswer(int code, String text, {String? retry}) {
  Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    json = null;
  }
  final body = json is Map ? json : const {};
  VpsFeedbackAnswer as(VpsFeedbackOutcome outcome) =>
      (outcome: outcome, id: null, retryAfter: null);
  return switch (code) {
    HttpStatus.ok when body['ok'] == true => (
      outcome: VpsFeedbackOutcome.sent,
      id: body['id'] is int ? body['id'] as int : null,
      retryAfter: null,
    ),
    HttpStatus.tooManyRequests => (
      outcome: VpsFeedbackOutcome.rateLimited,
      id: null,
      retryAfter: Duration(
        seconds: (int.tryParse(retry?.trim() ?? '') ?? 120).clamp(1, 86400),
      ),
    ),
    HttpStatus.requestEntityTooLarge => as(VpsFeedbackOutcome.tooLarge),
    HttpStatus.badRequest => as(VpsFeedbackOutcome.rejected),
    HttpStatus.notFound => as(VpsFeedbackOutcome.linkWrong),
    HttpStatus.serviceUnavailable when body['code'] == 'feature_off' => as(
      VpsFeedbackOutcome.featureOff,
    ),
    _ => as(VpsFeedbackOutcome.unreachable),
  };
}

/// Direct first, then through our own proxy: the panel may answer only one
/// way while the line is down. Whatever answer comes back first stands.
Future<VpsFeedbackAnswer> vpsPostFeedback(
  Uri base,
  Map<String, Object?> body, {
  int? proxyPort,
  String? proxyAuth,
  Set<String> pinnedSha256 = const {},
}) async {
  for (final port in vpsPanelRoutes(base, proxyPort)) {
    try {
      String? retry;
      final (code, text) = await _send(
        base.resolve('feedback'),
        body: body,
        proxyPort: port,
        proxyAuth: port == null ? null : proxyAuth,
        pinnedSha256: pinnedSha256,
        onHeaders: (h) => retry = h.value('retry-after'),
      );
      final answer = vpsFeedbackAnswer(code, text, retry: retry);
      if (answer.outcome != VpsFeedbackOutcome.unreachable) return answer;
    } catch (_) {}
  }
  return (outcome: VpsFeedbackOutcome.unreachable, id: null, retryAfter: null);
}

class VpsFeedbackItem {
  const VpsFeedbackItem({
    required this.id,
    required this.text,
    this.at,
    this.done = false,
    this.answer = '',
    this.answeredAt,
    this.unread,
  });

  final int id;
  final String text;
  final DateTime? at;
  final bool done;
  final String answer;
  final DateTime? answeredAt;
  final bool? unread;

  static List<VpsFeedbackItem>? listFromJson(Object? json) {
    if (json is! Map || json['items'] is! List) return null;
    return [
      for (final item in json['items'] as List)
        if (item is Map && item['id'] is int)
          VpsFeedbackItem(
            id: item['id'] as int,
            text: '${item['text'] ?? ''}',
            at: _panelTimestamp(item['created_at']),
            done: item['status'] == 'done',
            answer: '${item['answer'] ?? ''}',
            answeredAt: _panelTimestamp(item['answered_at']),
            unread: item['unread'] is bool ? item['unread'] as bool : null,
          ),
    ];
  }
}

Future<List<VpsFeedbackItem>?> vpsFetchFeedback(
  Uri base, {
  int? proxyPort,
  String? proxyAuth,
  Set<String> pinnedSha256 = const {},
  bool peek = false,
}) async {
  for (final port in vpsPanelRoutes(base, proxyPort)) {
    try {
      final (code, text) = await _send(
        base.resolve(peek ? 'feedback?peek=1' : 'feedback'),
        proxyPort: port,
        proxyAuth: port == null ? null : proxyAuth,
        pinnedSha256: pinnedSha256,
      );
      if (code != HttpStatus.ok) return null;
      return VpsFeedbackItem.listFromJson(jsonDecode(text));
    } on FormatException {
      return null;
    } catch (_) {}
  }
  return null;
}

/// Tells the panel these replies were shown, so only they become read. An id
/// with an entry in [shownAt] goes as `{"id", "answered_at"}`: the panel then
/// leaves a reply written after that one unread (server #329). Pass it only to
/// a panel with [VpsMember.feedbackSeenVersions]; an older one ignores those.
Future<bool> vpsMarkFeedbackSeen(
  Uri base,
  List<int> ids, {
  Map<int, DateTime> shownAt = const {},
  int? proxyPort,
  String? proxyAuth,
  Set<String> pinnedSha256 = const {},
}) async {
  if (ids.isEmpty) return true;
  final body = [
    for (final id in ids.take(50))
      switch (shownAt[id]) {
        final at? => {
          'id': id,
          'answered_at': at.millisecondsSinceEpoch ~/ 1000,
        },
        null => id,
      },
  ];
  for (final port in vpsPanelRoutes(base, proxyPort)) {
    try {
      final (code, _) = await _send(
        base.resolve('feedback/seen'),
        body: {'ids': body},
        proxyPort: port,
        proxyAuth: port == null ? null : proxyAuth,
        pinnedSha256: pinnedSha256,
      );
      return code == HttpStatus.ok;
    } catch (_) {}
  }
  return false;
}

/// Direct first, then through our own proxy; a gateway error tries the other
/// route too. Throws when no route answered at all.
Future<(int, String, String?)> vpsPanelCall(
  Uri url, {
  Map<String, Object?>? body,
  Map<String, String> headers = const {},
  int? proxyPort,
  String? proxyAuth,
  Set<String> pinnedSha256 = const {},
}) async {
  (int, String, String?)? answer;
  Object? error;
  for (final port in vpsPanelRoutes(url, proxyPort)) {
    try {
      String? retry;
      final (code, text) = await _send(
        url,
        body: body,
        headers: headers,
        proxyPort: port,
        proxyAuth: port == null ? null : proxyAuth,
        pinnedSha256: pinnedSha256,
        onHeaders: (h) => retry = h.value('retry-after'),
      );
      answer = (code, text, retry);
      if (code != HttpStatus.badGateway && code != HttpStatus.gatewayTimeout) {
        return answer;
      }
    } catch (e) {
      error = e;
    }
  }
  if (answer != null) return answer;
  throw error is Exception
      ? error
      : const SocketException('the panel did not answer');
}

/// The subscription whose member API is [base]: the one with the same
/// `/s/<token>/api/` path first, else another link to the same panel (same
/// origin: a link just replaced, say), whose pins vouch for that same
/// listener. Null when no subscription belongs to that panel: then nothing
/// is borrowed from another one and plain CA checks apply.
@visibleForTesting
Profile? vpsPanelSourceProfile(Iterable<Profile> profiles, Uri base) {
  Profile? sameOrigin;
  for (final profile in profiles) {
    final api = vpsApiBase(profile.url);
    if (api == null || !vpsSameOrigin(api, base)) continue;
    if (api.path == base.path) return profile;
    sameOrigin ??= profile;
  }
  return sameOrigin;
}

/// The certificate pins and the route for a panel request made outside the
/// member provider.
Future<({Set<String> pins, int? port, String? auth})> vpsPanelRoute(
  Ref ref,
  Uri base,
) async {
  final on = ref.read(isStartProvider) && !ref.read(suspendProvider);
  // The pins come from the subscription this panel belongs to, not from the
  // one picked now: a queued note for panel A must not borrow B's pins (or
  // lose A's own) because B is selected (#217).
  final profile = vpsPanelSourceProfile(ref.read(profilesProvider), base);
  final linked = profile == null ? null : linkPin(profile.url);
  final pins = profile == null
      ? const <String>{}
      : linked != null
      ? {linked}
      : await _pinnedFromProfileFile(
          profile.id,
          profile.lastUpdateDate,
          base.host,
        );
  // The running Core's nodes only vouch for the subscription it runs.
  final current = ref.read(currentProfileProvider);
  final viaCore =
      pins.isEmpty &&
      profile != null &&
      ref.mounted &&
      current?.id == profile.id &&
      current?.url == profile.url;
  final routePins = viaCore ? await _pinnedFromCore(ref, base.host) : pins;
  return (
    pins: routePins,
    port: on ? ref.read(patchClashConfigProvider).mixedPort : null,
    auth: on
        ? vpsLocalProxyAuth(ref.read(networkSettingProvider).authentication)
        : null,
  );
}

/// user:pass for our own mixed port, as typed, when it asks for one. The
/// username cannot hold ':' (the settings page drops it).
String? vpsLocalProxyAuth(AuthenticationProps auth) {
  if (!auth.enable || auth.username.isEmpty) return null;
  return '${auth.username}:${auth.password}';
}

/// reality | hy2 | tuic for a node definition, else null.
String? vpsLineKind(Map<String, dynamic> def) {
  return switch ('${def['type']}'.toLowerCase()) {
    'hysteria2' => 'hy2',
    'tuic' => 'tuic',
    'vless' when def['reality-opts'] != null => 'reality',
    _ => null,
  };
}

/// A proxy's server address for per-line health reports. Node definitions
/// carry their port separately; accept IPv6 literals but not host:port values.
String? vpsLineReportHost(Map<String, dynamic> def) {
  final raw = def['server'];
  if (raw is! String) return null;
  final host = _normHost(raw);
  if (host.isEmpty) return null;
  if (!host.contains(':')) return host;
  final ip = InternetAddress.tryParse(host);
  if (ip == null || ip.type != InternetAddressType.IPv6) return null;
  // InternetAddress.address is platform text (Windows does not compress
  // zeros), so the RFC 5952 form is built here to match the server.
  return vpsCompressIPv6(ip.rawAddress);
}

/// RFC 5952 text for a 16-byte IPv6 address: lower-case hex, no leading
/// zeros, and the longest run (two or more) of zero groups shortened to "::".
String vpsCompressIPv6(List<int> raw) {
  final groups = [for (var i = 0; i < 16; i += 2) (raw[i] << 8) | raw[i + 1]];
  var bestStart = -1, bestLen = 0;
  for (var i = 0; i < 8;) {
    if (groups[i] != 0) {
      i++;
      continue;
    }
    var j = i;
    while (j < 8 && groups[j] == 0) {
      j++;
    }
    if (j - i > bestLen) {
      bestStart = i;
      bestLen = j - i;
    }
    i = j;
  }
  String hex(Iterable<int> g) => g.map((v) => v.toRadixString(16)).join(':');
  if (bestLen < 2) return hex(groups);
  return '${hex(groups.take(bestStart))}::'
      '${hex(groups.skip(bestStart + bestLen))}';
}

/// The signed-in member for the current subscription, or null when it is
/// not a vps2vpn link.
final vpsMemberProvider = FutureProvider.autoDispose<VpsMemberResult?>((
  ref,
) async {
  ref.watch(vpsNodeStatusOwnerProvider);
  final (profileId, url, updatedAt) = ref.watch(
    currentProfileProvider.select(
      (p) => (p?.id, p?.url ?? '', p?.lastUpdateDate),
    ),
  );
  final base = vpsApiBase(url);
  if (base == null) return null;
  final on = ref.watch(isStartProvider) && !ref.watch(suspendProvider);
  final port = on
      ? ref.watch(patchClashConfigProvider.select((p) => p.mixedPort))
      : null;
  final proxyAuth = on
      ? vpsLocalProxyAuth(
          ref.watch(networkSettingProvider.select((s) => s.authentication)),
        )
      : null;
  final scope = VpsRequestScope();
  Timer? timer;
  var listening = true;
  var visible = ref.read(appVisibleProvider);
  var finished = false;
  DateTime? fetchedAt;
  var interval = const Duration(minutes: 5);
  void schedule() {
    timer?.cancel();
    if (!listening || !visible || !finished || !ref.mounted) return;
    final elapsed = fetchedAt == null
        ? Duration.zero
        : DateTime.now().difference(fetchedAt);
    final remaining = interval - elapsed;
    if (remaining <= Duration.zero) {
      ref.invalidateSelf();
    } else {
      timer = Timer(remaining, ref.invalidateSelf);
    }
  }

  ref.listen(appVisibleProvider, (_, next) {
    if (visible == next) return;
    visible = next;
    if (!visible) {
      timer?.cancel();
    } else {
      schedule();
    }
  });
  ref.onCancel(() {
    listening = false;
    timer?.cancel();
  });
  ref.onResume(() {
    listening = true;
    schedule();
  });
  ref.onDispose(() {
    timer?.cancel();
    scope.close();
  });
  final pins = await _pinnedSha256ForProfile(
    ref,
    profileId,
    updatedAt,
    url,
    base.host,
  );
  if (!ref.mounted || scope.closed) return null;
  final ours = await vpsProfileFromPanel(profileId);
  if (!ref.mounted || scope.closed) return null;
  final result = vpsPanelAnswer(
    await fetchMember(
      base,
      proxyPort: port,
      proxyAuth: proxyAuth,
      scope: scope,
      pinnedSha256: pins,
    ),
    ours: ours,
  );
  if (result == null) return null;
  if (result.problem == VpsPanelProblem.unreachable) {
    interval = const Duration(seconds: 30);
  }
  fetchedAt = DateTime.now();
  finished = true;
  schedule();
  return result.ownedBy((profileId, url));
});

/// [vpsMemberProvider] for the subscription in use. While it reloads after a
/// switch it still holds the old subscription's answer (its quota, its block,
/// its config version); here that reads as not known yet.
final vpsMemberNowProvider = Provider.autoDispose<AsyncValue<VpsMemberResult?>>(
  (ref) {
    final state = ref.watch(vpsMemberProvider);
    final owner = state.value?.owner;
    if (owner == null) return state;
    final current = ref.watch(
      currentProfileProvider.select((p) => (p?.id, p?.url ?? '')),
    );
    return owner == current ? state : const AsyncLoading();
  },
);

bool _always() => true;

/// Under the smart line every server group it lists is scanned: its own
/// members are groups, not lines. Null when [alive] turned false part way.
Future<List<VpsWatchedLine>?> vpsCollectWatchedLines(
  List<Group> groups, {
  required Future<Map<String, dynamic>?> Function(String name) define,
  bool Function() alive = _always,
}) async {
  if (groups.isEmpty) return const [];
  final smart = groups.where((g) => g.name == vpsSmartGroupName).firstOrNull;
  final fallback =
      groups
          .where((g) => g.type == GroupType.Selector && g.hidden != true)
          .firstOrNull ??
      groups.first;
  final head = smart ?? fallback;
  final positions = {for (final (i, g) in groups.indexed) g.name: i};
  final listed = {head.name};
  final candidates = [head];
  for (var i = 0; i < candidates.length; i++) {
    final children = <int>[];
    for (final proxy in candidates[i].all) {
      final index = positions[proxy.name];
      if (index != null && listed.add(proxy.name)) children.add(index);
    }
    // The first group to list a shared line supplies its test URL.
    children.sort();
    for (final index in children) {
      candidates.add(groups[index]);
    }
  }
  if (smart == null) {
    candidates.addAll(groups.where((g) => !listed.contains(g.name)));
  }
  final lines = <VpsWatchedLine>[];
  final seen = <String>{};
  for (final (i, group) in candidates.indexed) {
    final testUrl = group.testUrl ?? defaultTestUrl;
    for (final proxy in group.all) {
      if (positions.containsKey(proxy.name) || !seen.add(proxy.name)) continue;
      final def = await define(proxy.name);
      if (!alive()) return null;
      if (def == null) continue;
      final kind = vpsLineKind(def);
      final host = vpsLineReportHost(def);
      if (kind == null || host == null) continue;
      lines.add(
        VpsWatchedLine(
          name: proxy.name,
          kind: kind,
          host: host,
          testUrl: testUrl,
        ),
      );
    }
    if (smart == null && i + 1 >= listed.length && lines.isNotEmpty) break;
  }
  return lines;
}

/// Proxied bytes per watch round below which the client counts as idle.
const _vpsWatchActiveBytes = 64 * 1024;

final vpsLineWatchProvider = Provider.autoDispose<void>((ref) {
  if (ref.watch(safeModeProvider) ||
      Platform.environment.containsKey('FLUTTER_TEST') ||
      !ref.watch(isStartProvider) ||
      ref.watch(suspendProvider) ||
      ref.watch(coreStatusProvider) != CoreStatus.connected) {
    return;
  }
  final (profileId, url, updatedAt) = ref.watch(
    currentProfileProvider.select(
      (p) => (p?.id, p?.url ?? '', p?.lastUpdateDate),
    ),
  );
  final base = vpsApiBase(url);
  if (base == null) return;
  final core = ref.watch(coreHandlerProvider);
  final scope = VpsRequestScope();
  final targetHost = _normHost(base.host);
  var pinnedSha256 = const <String>{};
  num? proxiedBefore;
  final watch = VpsLineWatch(
    active: () async {
      final total = await core.getTotalTraffic(true);
      final proxied = total.up + total.down;
      final before = proxiedBefore;
      proxiedBefore = proxied;
      // The first round and a reset counter count as use. Below the floor is
      // the panel's own status and report requests, not the user's traffic.
      return before == null ||
          proxied < before ||
          proxied - before >= _vpsWatchActiveBytes;
    },
    lines: () async {
      if (!await ref.read(setupActionProvider.notifier).inputsApplied() ||
          await vpsProfileFromPanel(profileId) == false ||
          !ref.mounted) {
        return null;
      }
      final groups = ref.read(groupsProvider);
      if (groups.isEmpty) return null;
      final pins = <String>{
        ...await _pinnedFromProfileFile(profileId, updatedAt, base.host),
      };
      if (!ref.mounted) return null;
      final lines = await vpsCollectWatchedLines(
        groups,
        define: (name) async {
          final def = await core.getProxyDefinition(name);
          if (def != null) _collectPin(def, targetHost, pins);
          return def;
        },
        alive: () => ref.mounted,
      );
      if (lines == null) return null;
      pinnedSha256 = Set<String>.unmodifiable(pins);
      return lines;
    },
    probe: (line, maxAge) async {
      final delay = await core.testDelay(
        TestDelayParams(
          proxyName: line.name,
          testUrl: line.testUrl,
          timeout: 5000,
          maxAge: maxAge.inMilliseconds,
        ),
      );
      return (delay.value ?? -1) > 0;
    },
    report: (line, ok) => reportLine(
      base,
      line: line.kind,
      ok: ok,
      host: line.host,
      proxyPort: ref.read(patchClashConfigProvider).mixedPort,
      proxyAuth: vpsLocalProxyAuth(
        ref.read(networkSettingProvider).authentication,
      ),
      scope: scope,
      pinnedSha256: pinnedSha256,
    ),
  );
  ref.onDispose(() {
    watch.dispose();
    scope.close();
  });
  // A wake or a new network can leave a line dead; look before the timer does.
  ref.listen(
    networkResetsProvider,
    (_, _) => unawaited(watch.checkNow(fresh: true)),
  );
  watch.start();
});

/// Certificate pins for the current subscription's panel host (the leaf
/// certificate its Hysteria2/TUIC entries pin), empty when there are none.
final vpsPanelPinsProvider = FutureProvider.autoDispose<Set<String>>((
  ref,
) async {
  final (profileId, url, updatedAt) = ref.watch(
    currentProfileProvider.select(
      (p) => (p?.id, p?.url ?? '', p?.lastUpdateDate),
    ),
  );
  final base = vpsApiBase(url);
  if (base == null) return const {};
  return _pinnedSha256ForProfile(ref, profileId, updatedAt, url, base.host);
});

final _releaseFileName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
final _reservedReleaseName = RegExp(
  r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
  caseSensitive: false,
);
const _maxReleaseBytes = 512 * 1024 * 1024;
const _releaseTransferTimeout = Duration(minutes: 8);
final _activeReleaseDownloads = <String>{};

const vpsReleaseRepository = 'xydadada/vps2vpn-client';

/// CI's stand-in for the releases API; only a loopback address is taken.
final _releaseFeed = vpsLoopbackLink(
  Platform.environment['VPS2VPN_RELEASE_FEED'],
);

/// Null when nothing is published. When the API's hourly quota is spent the
/// tag comes from the release page's redirect.
Future<VpsClientRelease?> vpsLatestGitHubRelease({
  required bool installed,
  int? proxyPort,
  String? proxyAuth,
}) async {
  final feed = _releaseFeed;
  // The test feed is on loopback, which the proxy will not carry.
  final client = feed != null
      ? _client()
      : _client(proxyPort: proxyPort, proxyAuth: proxyAuth);
  try {
    final api = await client
        .getUrl(
          feed != null
              ? Uri.parse(feed)
              : Uri.https(
                  'api.github.com',
                  '/repos/$vpsReleaseRepository/releases/latest',
                ),
        )
        .timeout(const Duration(seconds: 15));
    api.headers
      ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
      ..set(HttpHeaders.userAgentHeader, 'vps2vpn');
    final res = await api.close().timeout(const Duration(seconds: 15));
    final text = await _readBoundedUtf8(
      res,
      maxBytes: 2 << 20,
    ).timeout(const Duration(seconds: 20));
    if (res.statusCode == HttpStatus.notFound) return null;
    if (res.statusCode == HttpStatus.ok) {
      return vpsReleaseFromGitHub(jsonDecode(text), installed: installed);
    }
    if (feed != null) {
      throw HttpException('feed answered HTTP ${res.statusCode}');
    }
    final page = await client
        .getUrl(
          Uri.https('github.com', '/$vpsReleaseRepository/releases/latest'),
        )
        .timeout(const Duration(seconds: 15));
    page.followRedirects = false;
    final moved = await page.close().timeout(const Duration(seconds: 15));
    unawaited(moved.drain<void>().catchError((_) {}));
    final location = moved.headers.value(HttpHeaders.locationHeader) ?? '';
    final segments = Uri.tryParse(location)?.pathSegments ?? const [];
    final at = segments.indexOf('tag') + 1;
    if (!moved.isRedirect || at == 0 || at >= segments.length) {
      throw HttpException('GitHub answered HTTP ${res.statusCode}');
    }
    return vpsReleaseFromGitHub({
      'tag_name': segments[at],
    }, installed: installed);
  } finally {
    client.close(force: true);
  }
}

VpsClientRelease? vpsReleaseFromGitHub(
  Object? json, {
  required bool installed,
}) {
  if (json is! Map || json['draft'] == true || json['prerelease'] == true) {
    return null;
  }
  final tag = '${json['tag_name'] ?? ''}'.trim();
  final version = tag.replaceFirst(VpsClientRelease._leadingV, '');
  if (!_dottedVersion.hasMatch(version)) return null;
  final listed = <String, Uri>{};
  final assets = json['assets'];
  if (assets is List) {
    for (final a in assets) {
      if (a is! Map) continue;
      // Parsed first, so "../" cannot step out of the repository.
      final url = Uri.tryParse('${a['browser_download_url'] ?? ''}');
      if (url != null && '$url'.startsWith(_releaseDownloads)) {
        listed['${a['name']}'] = url;
      }
    }
  }
  Uri file(String name) =>
      listed[name] ??
      Uri.https(
        'github.com',
        '/$vpsReleaseRepository/releases/download/$tag/$name',
      );
  final windows = installed
      ? 'vps2vpn-$version-windows-amd64-setup.exe'
      : 'vps2vpn-$version-windows-amd64-portable.zip';
  final page = Uri.tryParse('${json['html_url'] ?? ''}');
  final body = '${json['body'] ?? ''}'.trim();
  return VpsClientRelease(
    version: version,
    notes: body.isEmpty || body.startsWith(_testReleaseBody) ? null : body,
    url: page != null && page.isScheme('https')
        ? page
        : Uri.https('github.com', '/$vpsReleaseRepository/releases/tag/$tag'),
    files: {'windows': file(windows)},
  );
}

const _testReleaseBody = 'Pre-release for the automated installer check';

// Assets elsewhere are ignored even though the signature would refuse them.
const _releaseDownloads =
    'https://github.com/$vpsReleaseRepository/releases/download/';

final _dottedVersion = RegExp(r'^\d+(\.\d+){1,3}$');
final _blankParagraph = RegExp(r'\r?\n\s*\r?\n');
final _cjkChar = RegExp(r'[\u4e00-\u9fff]');
final _lineBreak = RegExp(r'\r?\n');
final _markdownBullet = RegExp(r'^\s*([-*+]|\d+\.)\s+');
final _markdownEmphasis = RegExp(r'\*\*|__|`');

String? vpsReleaseSummary(String? notes, {required bool zh}) {
  if (notes == null) return null;
  final paragraphs = [
    for (final p in notes.split(_blankParagraph))
      if (_plain(p) case final text when text.isNotEmpty) text,
  ];
  if (paragraphs.isEmpty) return null;
  return paragraphs.firstWhere(
    (p) => _cjkChar.hasMatch(p) == zh,
    orElse: () => paragraphs.first,
  );
}

String _plain(String markdown) => [
  for (final line in markdown.split(_lineBreak))
    if (!line.trimLeft().startsWith('#'))
      if (line.replaceFirst(_markdownBullet, '').trim() case final text
          when text.isNotEmpty)
        text.replaceAll(_markdownEmphasis, ''),
].join(' ');

/// Download a release only over verified or explicitly pinned HTTPS, and keep
/// it only when `<url>.sig` is the release key's signature for it (see
/// update_signing.dart) and, given [currentVersion], its file name carries a
/// newer version. Otherwise [VpsUpdateRejected] and nothing is kept.
/// Staging is isolated, and overlapping downloads to the same destination
/// are rejected even when callers spell that destination differently.
/// Direct first, then through our own proxy at [proxyPort] (a panel reachable
/// only over the VPN). One lock covers both attempts; a bad link or name, a
/// rejected signature, a disk error or a program error is final.
Future<File> vpsDownloadRelease(
  Uri url,
  Directory dir, {
  Set<String> pinnedSha256 = const {},
  String? currentVersion,
  String publicKeyHex = vpsUpdatePublicKeyHex,
  void Function(int received, int total)? onProgress,
  int? proxyPort,
  String? proxyAuth,
  // GitHub: a direct connection may reach it only at a crawl.
  bool proxyFirst = false,
}) async {
  if (!url.isScheme('https')) {
    throw const HttpException('Release link is not HTTPS');
  }
  final name = url.pathSegments.isEmpty ? '' : url.pathSegments.last;
  if (!_releaseFileName.hasMatch(name) ||
      name.endsWith('.') ||
      _reservedReleaseName.hasMatch(name)) {
    throw const HttpException('Unexpected release file name');
  }
  if (currentVersion != null) {
    // The signature covers the file name, so its version cannot be faked: an
    // older signed installer cannot be passed off as an update.
    final version = vpsUpdateFileVersion(name);
    if (version == null || !vpsVersionNewer(version, currentVersion)) {
      throw const VpsUpdateRejected('notNewer');
    }
  }

  // Symlinked parents and case aliases must map to one logical lock.
  final canonicalDirectory = await dir.resolveSymbolicLinks();
  final targetPath = File(
    '$canonicalDirectory${Platform.pathSeparator}$name',
  ).absolute.path;
  final targetKey = (Platform.isWindows || Platform.isMacOS)
      ? targetPath.toLowerCase()
      : targetPath;
  if (!_activeReleaseDownloads.add(targetKey)) {
    throw const HttpException('Release download already in progress');
  }
  try {
    final order = proxyFirst ? [?proxyPort, null] : [null, ?proxyPort];
    for (final (i, port) in order.indexed) {
      try {
        return await _downloadReleaseVia(
          url,
          dir,
          name,
          port: port,
          proxyAuth: port == null ? null : proxyAuth,
          pinnedSha256: pinnedSha256,
          publicKeyHex: publicKeyHex,
          onProgress: onProgress,
        );
      } on VpsUpdateRejected {
        rethrow;
      } on FileSystemException {
        rethrow;
      } on Exception {
        if (i == order.length - 1) rethrow;
      }
    }
    throw StateError('unreachable');
  } finally {
    _activeReleaseDownloads.remove(targetKey);
  }
}

/// One transfer of the already checked [name], direct or through [port].
Future<File> _downloadReleaseVia(
  Uri url,
  Directory dir,
  String name, {
  required int? port,
  required String? proxyAuth,
  required Set<String> pinnedSha256,
  required String publicKeyHex,
  void Function(int received, int total)? onProgress,
}) async {
  final out = File('${dir.path}${Platform.pathSeparator}$name');
  HttpClient? client;
  Directory? staging;
  try {
    client = _client(
      proxyPort: port,
      proxyAuth: proxyAuth,
      base: url,
      pinnedSha256: pinnedSha256,
    );
    // A private temp directory prevents predictable .part path collisions and
    // prevents following a pre-existing symlink to an unrelated user file.
    staging = await dir.createTemp('.vps2vpn-release-');
    final part = File('${staging.path}${Platform.pathSeparator}$name.part');
    final res = await _getFollowing(client, url);
    if (res.statusCode != HttpStatus.ok) {
      // Do not drain an unbounded 4xx/5xx response: close the client below.
      throw HttpException('Download failed (HTTP ${res.statusCode})');
    }

    final total = res.contentLength > 0 ? res.contentLength : 0;
    final output = await part.open(mode: FileMode.write);
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    final elapsed = Stopwatch()..start();
    var size = 0;
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        size += chunk.length;
        if (size > _maxReleaseBytes) {
          throw const HttpException('Release file too large');
        }
        if (elapsed.elapsed > _releaseTransferTimeout) {
          throw const HttpException('Release download took too long');
        }
        // Await disk I/O: IOSink.add queues unbounded pending writes on slow disks.
        await output.writeFrom(chunk);
        hasher.add(chunk);
        onProgress?.call(size, total);
      }
    } finally {
      await output.close();
    }
    hasher.close();
    if (size == 0) {
      throw const HttpException('Release file was empty');
    }
    // A connection that dropped part way is a failed transfer to try again,
    // not a file whose signature is wrong.
    if (total > 0 && size != total) {
      throw const HttpException('Release download was cut short');
    }
    final signature = await _fetchSignature(client, url, name);
    if (signature == null) throw const VpsUpdateRejected('unsigned');
    if (!vpsVerifyUpdate(
      fileName: name,
      sha256Hex: digest.value.toString(),
      size: size,
      signatureText: signature,
      publicKeyHex: publicKeyHex,
    )) {
      throw const VpsUpdateRejected('badSignature');
    }
    final stagedSignature = File(
      '${staging.path}${Platform.pathSeparator}signature.part',
    );
    await stagedSignature.writeAsString(signature, flush: true);
    final signaturePath = '${out.path}.sig';
    final backupPath = '${staging.path}${Platform.pathSeparator}signature.old';
    final oldType = await FileSystemEntity.type(
      signaturePath,
      followLinks: false,
    );
    final backup = switch (oldType) {
      FileSystemEntityType.file => await _renameRelease(
        () => File(signaturePath).rename(backupPath),
      ),
      FileSystemEntityType.link => await _renameRelease(
        () => Link(signaturePath).rename(backupPath),
      ),
      FileSystemEntityType.notFound => null,
      _ => throw const FileSystemException('Invalid signature destination'),
    };
    var signatureKept = false;
    try {
      await _renameRelease(() => stagedSignature.rename(signaturePath));
      signatureKept = true;
      return await _renameRelease(() => part.rename(out.path));
    } catch (_) {
      try {
        if (backup is File) {
          await _renameRelease(() => backup.rename(signaturePath));
        } else if (backup is Link) {
          await _renameRelease(() => backup.rename(signaturePath));
        } else if (signatureKept) {
          await File(signaturePath).delete();
        }
      } catch (_) {
        staging = null; // Retain the recovery copy if restoring it was denied.
        rethrow;
      }
      rethrow;
    }
  } finally {
    client?.close(force: true);
    if (staging != null) {
      await staging.delete(recursive: true);
    }
  }
}

Future<T> _renameRelease<T>(Future<T> Function() rename) async {
  for (var attempt = 1; ; attempt++) {
    try {
      return await rename();
    } on FileSystemException {
      if (!Platform.isWindows || attempt >= 5) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
    }
  }
}

/// GETs [url] through up to five HTTPS redirects: GitHub serves release files
/// from another host. The signature, not the host, vouches for the file.
Future<HttpClientResponse> _getFollowing(HttpClient client, Uri url) async {
  var at = url;
  for (var hop = 0; ; hop++) {
    final req = await client.getUrl(at).timeout(const Duration(seconds: 15));
    req.followRedirects = false;
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (!const {301, 302, 303, 307, 308}.contains(res.statusCode)) return res;
    final location = res.headers.value(HttpHeaders.locationHeader);
    unawaited(res.drain<void>().catchError((_) {}));
    final next = location == null ? null : at.resolve(location);
    if (hop >= 5 || next == null || !next.isScheme('https')) {
      throw HttpException('Unexpected redirect to $location');
    }
    at = next;
  }
}

/// `<installer>.sig` next to the download, or null when there is none.
Future<String?> _fetchSignature(HttpClient client, Uri url, String name) async {
  final sigUrl = url.replace(
    pathSegments: [
      ...url.pathSegments.take(url.pathSegments.length - 1),
      '$name.sig',
    ],
  );
  final res = await _getFollowing(client, sigUrl);
  if (res.statusCode != HttpStatus.ok) {
    if (res.statusCode == HttpStatus.notFound) return null;
    throw HttpException('Signature download failed (HTTP ${res.statusCode})');
  }
  return _readBoundedUtf8(
    res,
    maxBytes: 4096,
  ).timeout(const Duration(seconds: 15));
}
