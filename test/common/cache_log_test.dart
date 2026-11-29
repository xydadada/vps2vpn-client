import 'dart:io';

import 'package:fl_clash/common/cache.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailingCache implements CacheManager {
  final requested = <String>[];

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    requested.add(key);
    throw const FileSystemException('REDACTED_MESSAGE', 'REDACTED_PATH');
  }

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) async {
    requested.add(url);
    throw const FormatException('REDACTED_MESSAGE', 'REDACTED_SOURCE');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CaptureLogger extends CacheLogger {
  final messages = <String>[];

  @override
  void log(String message, CacheManagerLogLevel level) {
    messages.add(message);
  }
}

void main() {
  test(
    'cache failures omit source URLs and messages without skipping fallback',
    () async {
      final previous = cacheLogger;
      final logger = _CaptureLogger();
      cacheLogger = logger;
      addTearDown(() => cacheLogger = previous);
      final cache = _FailingCache();
      const url =
          'https://REDACTED:REDACTED@example.com/REDACTED?credential=REDACTED';

      expect(await cache.getFileStreamV2(url).toList(), isEmpty);

      expect(cache.requested, [url, url]);
      expect(logger.messages, hasLength(2));
      expect(
        logger.messages.first,
        contains('cached file (FileSystemException)'),
      );
      expect(logger.messages.last, contains('download file (FormatException)'));
      expect(logger.messages.join('\n'), isNot(contains('REDACTED')));
      expect(logger.messages.join('\n'), isNot(contains('example.com')));
    },
  );
}
