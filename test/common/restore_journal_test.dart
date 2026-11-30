import 'dart:io';

import 'package:drift/native.dart';
import 'package:fl_clash/common/backup.dart';
import 'package:fl_clash/common/restore_journal.dart';
import 'package:fl_clash/database/database.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// #228: a restore killed between replacing files and committing the rows
/// ends, at the next start, as the whole old state or the whole new one.
void main() {
  late Directory home;
  late RestoreJournal journal;
  late Directory staging;
  final one = BackupEntries.profile(1);
  final two = BackupEntries.profile(2);

  File at(String entry) => File(BackupEntries.resolve(home.path, entry));

  setUp(() {
    home = Directory.systemTemp.createTempSync('flclash-journal-');
    staging = Directory.systemTemp.createTempSync('flclash-journal-staging-');
    journal = RestoreJournal(home.path);
    at(one)
      ..createSync(recursive: true)
      ..writeAsStringSync('old-1');
    for (final entry in [one, two]) {
      File(BackupEntries.resolve(staging.path, entry))
        ..createSync(recursive: true)
        ..writeAsStringSync('new-${entry == one ? 1 : 2}');
    }
  });

  tearDown(() {
    home.deleteSync(recursive: true);
    staging.deleteSync(recursive: true);
  });

  Future<void> halfway(String id) async {
    await journal.begin(id, [one, two]);
    await journal.publish(one, BackupEntries.resolve(staging.path, one));
    // killed here: two is not in yet, and no rows were written
  }

  Future<RestoreRecovery> restart({bool committed = false}) {
    final forgotten = <String>[];
    return journal.recover(
      committed: (_) async => committed,
      forget: (id) async => forgotten.add(id),
    );
  }

  test('nothing to do without a journal', () async {
    expect(await restart(), RestoreRecovery.none);
    expect(at(one).readAsStringSync(), 'old-1');
  });

  test('rows not committed: the old files come back', () async {
    await halfway('a');
    expect(at(one).readAsStringSync(), 'new-1');
    expect(await restart(), RestoreRecovery.rolledBack);
    expect(at(one).readAsStringSync(), 'old-1');
    expect(at(two).existsSync(), isFalse);
    expect(Directory(journal.dirPath).existsSync(), isFalse);
    expect(await restart(), RestoreRecovery.none); // idempotent
  });

  test('rows committed: the new files stay', () async {
    await halfway('b');
    await journal.publish(two, BackupEntries.resolve(staging.path, two));
    expect(await restart(committed: true), RestoreRecovery.completed);
    expect(at(one).readAsStringSync(), 'new-1');
    expect(at(two).readAsStringSync(), 'new-2');
    expect(Directory(journal.dirPath).existsSync(), isFalse);
  });

  test('killed while saving the old copies: nothing was replaced', () async {
    Directory(journal.dirPath).createSync(recursive: true);
    expect(await restart(), RestoreRecovery.rolledBack);
    expect(at(one).readAsStringSync(), 'old-1');
  });

  test('a rollback that fails keeps the journal for the next try', () async {
    await halfway('c');
    // a directory where the file should go cannot be replaced by a file
    at(one).deleteSync();
    Directory(at(one).path).createSync();
    expect(await restart(), RestoreRecovery.failed);
    expect(Directory(journal.dirPath).existsSync(), isTrue);
    Directory(at(one).path).deleteSync();
    expect(await restart(), RestoreRecovery.rolledBack);
    expect(at(one).readAsStringSync(), 'old-1');
  });

  test('a second restore waits until the first is recovered', () async {
    await halfway('d');
    expect(() => journal.begin('e', [one]), throwsStateError);
  });

  test('the mark is committed with the rows, and only then', () async {
    final db = Database(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.hasRestoreMark('f'), isFalse);
    await db.customStatement(
      'CREATE TRIGGER refuse BEFORE INSERT ON profiles '
      "BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );
    const profile = Profile(
      id: 1,
      label: 'One',
      autoUpdateDuration: Duration.zero,
    );
    await expectLater(
      db.restore([profile], [], [], [], [], commitMark: 'f'),
      throwsA(anything),
    );
    expect(await db.hasRestoreMark('f'), isFalse);
    await db.customStatement('DROP TRIGGER refuse');
    await db.restore([profile], [], [], [], [], commitMark: 'f');
    expect(await db.hasRestoreMark('f'), isTrue);
    await db.forgetRestoreMark('f');
    expect(await db.hasRestoreMark('f'), isFalse);
  });
}
