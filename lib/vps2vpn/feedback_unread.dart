import 'dart:convert';

import 'package:crypto/crypto.dart';

String vpsFeedbackUnreadKey(int profileId, String source) =>
    'ToldUnreadV2${sha256.convert(utf8.encode('$profileId\n$source'))}';

class VpsFeedbackUnread {
  VpsFeedbackUnread({required this.load, required this.save});

  final Future<String?> Function(String key) load;
  final Future<void> Function(String key, String value) save;
  final _known = <String, int>{};
  Future<void> _pending = Future.value();

  Future<void> observe({
    required String key,
    required int unread,
    required bool Function() isCurrent,
    required bool Function() show,
  }) {
    final next = _pending.then((_) async {
      if (!isCurrent()) return;
      var previous = _known[key];
      if (previous == null) {
        previous = int.tryParse(await load(key) ?? '') ?? 0;
        if (!isCurrent()) return;
        _known[key] = previous;
      }
      if (unread == previous || !isCurrent()) return;
      if (unread > previous && !show()) return;
      // Keep the in-process receipt if persistence fails, preventing repeat banners.
      _known[key] = unread;
      await save(key, '$unread');
    });
    _pending = next.catchError((Object _) {});
    return next;
  }
}
