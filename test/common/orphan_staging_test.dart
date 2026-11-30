import 'dart:io';

import 'package:fl_clash/common/file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';

/// #86: a write killed between staging and rename leaves its staging file.
void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('flclash-orphans-'));
  tearDown(() => root.deleteSync(recursive: true));

  File make(String name, {Duration age = const Duration(hours: 1)}) {
    final file = File(join(root.path, name))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    file.setLastModifiedSync(DateTime.now().subtract(age));
    return file;
  }

  test('removes only old staging files of other processes', () async {
    final orphan = make('profiles/1.yaml.4242.k3j9.tmp');
    final nested = make('mitm/a/b.js.77.1700000000000.tmp');
    final fresh = make('config.yaml.4243.zz.tmp', age: Duration.zero);
    final ours = make('shared_preferences.json.$pid.abc.tmp');
    final unrelated = [
      make('profiles/1.yaml'),
      make('notes.tmp'),
      make('cache.x.tmp'),
      make('report.12.tmp.bak'),
    ];

    expect(await cleanOrphanStaging(root), 2);

    expect(orphan.existsSync(), isFalse);
    expect(nested.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue, reason: 'a live writer');
    expect(ours.existsSync(), isTrue, reason: 'this process');
    for (final file in unrelated) {
      expect(file.existsSync(), isTrue, reason: file.path);
    }
  });

  test('a missing directory is nothing to clean', () async {
    expect(await cleanOrphanStaging(Directory(join(root.path, 'none'))), 0);
  });

  test('an atomic write after a crash leaves nothing behind', () async {
    final target = File(join(root.path, 'a.json'));
    make('a.json.999999.dead.tmp');
    await target.writeAsStringAtomically('{}');
    await cleanOrphanStaging(root);
    expect(root.listSync().map((e) => basename(e.path)), ['a.json']);
  });
}
