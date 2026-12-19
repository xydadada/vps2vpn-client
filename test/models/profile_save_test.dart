import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('profile_save_test');
    await useAppPaths(tempDir);
  });

  tearDownAll(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('Profile.saveFile', () {
    // EditProfileView relies on this throwing rather than silently
    // succeeding, so a caller-level try/catch can surface the failure.
    test('rejects an invalid config without touching the saved file', () async {
      final profile = Profile.normal(label: 'p');
      final bytes = Uint8List.fromList(utf8.encode('bad: ['));
      String? temporaryPath;

      await expectLater(
        profile.saveFile(
          bytes,
          validate: (path, _) async {
            temporaryPath = path;
            return 'invalid config';
          },
        ),
        throwsA(
          isA<MessageException>().having(
            (e) => e.message,
            'message',
            'invalid config',
          ),
        ),
      );

      final savedFile = await profile.file;
      expect(await savedFile.length(), 0);
      expect(await File(temporaryPath!).exists(), isFalse);
    });

    test('cleans the temporary config when validation throws', () async {
      final profile = Profile.normal(label: 'p');
      final failure = StateError('validator failure');
      String? temporaryPath;

      await expectLater(
        profile.saveFile(
          Uint8List.fromList(utf8.encode('proxies: []')),
          validate: (path, _) async {
            temporaryPath = path;
            throw failure;
          },
        ),
        throwsA(same(failure)),
      );
      expect(await File(temporaryPath!).exists(), isFalse);
    });

    test('rechecks ownership before retrying a blocked rename', () async {
      final profile = Profile.normal(label: 'p');
      final target = await profile.file;
      await target.delete();
      final blocked = await Directory(target.path).create();
      final superseded = StateError('source changed');
      var checks = 0;
      String? temporaryPath;
      await expectLater(
        profile.saveFile(
          Uint8List.fromList(utf8.encode('proxies: []')),
          validate: (path, _) async {
            temporaryPath = path;
            return null;
          },
          checkCommit: () {
            if (++checks == 2) throw superseded;
          },
        ),
        throwsA(same(superseded)),
      );
      expect(checks, 2);
      expect(await blocked.exists(), isTrue);
      expect(await File(temporaryPath!).exists(), isFalse);
    });

    test('copies validated bytes and stamps the update time', () async {
      final profile = Profile.normal(label: 'p');
      final bytes = Uint8List.fromList(utf8.encode('proxies: []'));

      final saved = await profile.saveFile(
        bytes,
        validate: (_, _) async => null,
      );

      expect(saved.lastUpdateDate, isNotNull);
      final savedFile = await profile.file;
      expect(await savedFile.readAsString(), 'proxies: []');
    });

    test('validates with the profile age key', () async {
      final profile = Profile.normal(
        label: 'p',
      ).copyWith(ageSecretKey: 'AGE-SECRET-KEY-1A');
      final bytes = Uint8List.fromList(utf8.encode('proxies: []'));
      String? ageSecretKey;

      await profile.saveFile(
        bytes,
        validate: (_, key) async {
          ageSecretKey = key;
          return null;
        },
      );

      expect(ageSecretKey, 'AGE-SECRET-KEY-1A');
    });
  });
}
