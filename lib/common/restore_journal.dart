// vps2vpn: a restore replaces files first and database rows second. A process
// killed in between left the new files beside the old rows, and the copies
// needed to undo it lived in a temp directory nothing looked at again. The
// journal keeps those copies in the data directory until the rows are known
// to be committed (a mark written in the same SQLite transaction), so the next
// start can finish either way: the whole old state or the whole new one.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:fl_clash/common/backup.dart';
import 'package:fl_clash/common/file.dart';
import 'package:path/path.dart';

const restoreJournalDirName = 'restore-journal';

enum RestoreRecovery {
  /// No restore was interrupted.
  none,

  /// The rows had not been committed: the old files are back.
  rolledBack,

  /// The rows had been committed: the new files stay.
  completed,

  /// The old files could not be put back; the journal is kept for next time.
  failed,
}

class RestoreJournal {
  RestoreJournal(this.homeDirPath);

  final String homeDirPath;

  String get dirPath => join(homeDirPath, restoreJournalDirName);

  String get _journalPath => join(dirPath, 'journal.json');

  String _oldPath(String entry) =>
      BackupEntries.resolve(join(dirPath, 'old'), entry);

  static String newId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// Keeps a copy of every [entries] target that exists, then records the
  /// list. Nothing is replaced before this returns.
  Future<void> begin(String id, Iterable<String> entries) async {
    final dir = Directory(dirPath);
    if (await dir.exists()) {
      throw StateError('an earlier restore has not been recovered');
    }
    await dir.create(recursive: true);
    final replaced = <String, bool>{};
    for (final entry in entries) {
      final target = File(BackupEntries.resolve(homeDirPath, entry));
      final exists = await target.exists();
      if (exists) {
        await File(_oldPath(entry)).parent.create(recursive: true);
        await target.copy(_oldPath(entry));
      }
      replaced[entry] = exists;
    }
    await File(
      _journalPath,
    ).writeAsStringAtomically(jsonEncode({'id': id, 'replaced': replaced}));
  }

  /// Replaces one target with [source] in a single rename.
  Future<void> publish(String entry, String source) async {
    await File(
      source,
    ).copyAtomically(BackupEntries.resolve(homeDirPath, entry));
  }

  Future<({String id, Map<String, bool> replaced})?> _read() async {
    final file = File(_journalPath);
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is! Map || json['id'] is! String || json['replaced'] is! Map) {
        return null;
      }
      return (
        id: json['id'] as String,
        replaced: {
          for (final MapEntry(:key, :value)
              in (json['replaced'] as Map).entries)
            if (key is String && value is bool) key: value,
        },
      );
    } on FormatException {
      return null;
    }
  }

  /// Puts every recorded target back as it was. The journal stays when any
  /// of them fails, so nothing needed to retry is lost.
  Future<bool> rollBack() async {
    final journal = await _read();
    if (journal == null) {
      // Killed while saving the old copies: nothing was replaced yet.
      await finish();
      return true;
    }
    var failed = false;
    for (final MapEntry(key: entry, value: existed)
        in journal.replaced.entries) {
      final target = File(BackupEntries.resolve(homeDirPath, entry));
      try {
        if (existed) {
          await publish(entry, _oldPath(entry));
        } else {
          await target.safeDelete();
        }
      } catch (_) {
        failed = true;
      }
    }
    if (failed) return false;
    await finish();
    return true;
  }

  Future<void> finish() => Directory(dirPath).safeDelete(recursive: true);

  /// Run at start, before anything reads the profiles. [committed] says
  /// whether the database holds the mark of restore `id`; [forget] drops it.
  Future<RestoreRecovery> recover({
    required Future<bool> Function(String id) committed,
    required Future<void> Function(String id) forget,
  }) async {
    if (!await Directory(dirPath).exists()) return RestoreRecovery.none;
    final journal = await _read();
    if (journal != null && await committed(journal.id)) {
      await finish();
      await forget(journal.id);
      return RestoreRecovery.completed;
    }
    return await rollBack()
        ? RestoreRecovery.rolledBack
        : RestoreRecovery.failed;
  }
}
