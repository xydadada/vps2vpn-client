import 'dart:convert';

import 'package:crypto/crypto.dart';

String vpsFeedbackUnreadKey(int profileId, String source) =>
    'ToldUnreadV2${sha256.convert(utf8.encode('$profileId\n$source'))}';

class VpsFeedbackUnread {
  VpsFeedbackUnread({required this.load, required this.save});

  final Future<String?> Function(String key) load;
  final Future<void> Function(String key, String value) save;
  final _known = <String, String>{};
  Future<void> _pending = Future.value();

  /// [replies] names each unread reply ("id:answered_at"); a panel without it
  /// gives only the count, and then only a rise is news (#313).
  Future<void> observe({
    required String key,
    required int unread,
    List<String>? replies,
    required bool Function() isCurrent,
    required bool Function() show,
  }) {
    final next = _pending.then((_) async {
      if (!isCurrent()) return;
      var previous = _known[key];
      if (previous == null) {
        previous = await load(key) ?? '';
        if (!isCurrent()) return;
        _known[key] = previous;
      }
      final parts = previous.split('|');
      final told = parts.length > 1
          ? parts[1].split(',').where((r) => r.isNotEmpty).toSet()
          : null;
      final fresh = replies != null && told != null
          ? replies.any((reply) => !told.contains(reply))
          : unread > (int.tryParse(parts.first) ?? 0);
      final value = replies == null ? '$unread' : '$unread|${replies.join(',')}';
      if (value == previous || !isCurrent()) return;
      if (fresh && !show()) return;
      // Keep the in-process receipt if persistence fails, preventing repeat banners.
      _known[key] = value;
      await save(key, value);
    });
    _pending = next.catchError((Object _) {});
    return next;
  }
}
