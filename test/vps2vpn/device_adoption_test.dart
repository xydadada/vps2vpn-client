import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:fl_clash/database/database.dart' as db;
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/vps2vpn/devices.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _old = 'https://example.com/s/REDACTEDoldcredential/';
const _new = 'https://example.com/s/REDACTEDnewcredential/';
const _other = 'https://example.com/s/REDACTEDothercredential/';
const _profile = Profile(
  id: 1,
  type: ProfileType.url,
  url: _old,
  label: 'Original',
  autoUpdateDuration: Duration.zero,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late db.Database database;
  late ProviderContainer container;
  late Profiles owner;
  late Map<String, String> store;
  final load = vpsDeviceLoad;
  final save = vpsDeviceSave;

  setUp(() async {
    database = db.Database(NativeDatabase.memory());
    db.database = database;
    await database.profiles.put(_profile.toCompanion());
    container = ProviderContainer();
    container.listen(profilesProvider, (_, _) {});
    await pumpEventQueue();
    owner = container.read(profilesProvider.notifier);
    store = {};
    vpsResetDeviceId();
    vpsDeviceLoad = (key) async => store[key];
    vpsDeviceSave = (key, value) async => store[key] = value;
  });
  tearDown(() async {
    container.dispose();
    await database.close();
    vpsDeviceLoad = load;
    vpsDeviceSave = save;
    vpsResetDeviceId();
  });

  Future<Profile?> adopt(Object source, String link) => owner.adoptUrl(
    id: _profile.id,
    source: source,
    oldUrl: _old,
    newUrl: link,
  );

  Future<(int, String, String?)> success(
    String path, {
    Map<String, Object?>? body,
    Map<String, String> headers = const {},
  }) async => (200, jsonEncode({'ok': true, 'sub_url': _new}), null);

  test(
    'only the credential changes; concurrent metadata survives in SQLite',
    () async {
      final source = owner.sourceIdentity(1)!;
      owner.put(_profile.copyWith(label: 'Edited', selectedMap: {'G': 'B'}));
      final moved = await adopt(source, _new);
      expect(moved?.label, 'Edited');
      expect(moved?.selectedMap, {'G': 'B'});
      final saved = await database.profilesDao.get(1);
      expect(saved?.url, _new);
      expect(saved?.label, 'Edited');
      expect(saved?.selectedMap, {'G': 'B'});
    },
  );

  test('a deleted row is not reinserted by an old response', () async {
    final source = owner.sourceIdentity(1)!;
    await owner.del(1);
    expect(await adopt(source, _new), isNull);
    expect(container.read(profilesProvider).map((p) => p.id), isEmpty);
    expect(await database.profilesDao.get(1), isNull);
  });

  test('source A to B to A invalidates an old operation', () async {
    final source = owner.sourceIdentity(1)!;
    owner.put(_profile.copyWith(url: _other));
    owner.put(_profile);
    expect(await adopt(source, _new), isNull);
    await pumpEventQueue();
    expect((await database.profilesDao.get(1))?.url, _old);
  });

  test(
    'a deleted and recreated ID does not inherit the old source token',
    () async {
      final source = owner.sourceIdentity(1)!;
      await owner.del(1);
      owner.put(_profile);
      expect(await adopt(source, _new), isNull);
      await pumpEventQueue();
      expect((await database.profilesDao.get(1))?.url, _old);
    },
  );

  test(
    'the SQL predicate rejects a row removed outside the notifier',
    () async {
      final source = owner.sourceIdentity(1)!;
      await database.customStatement('DELETE FROM profiles WHERE id = 1');
      expect(await adopt(source, _new), isNull);
      expect(await database.profilesDao.get(1), isNull);
    },
  );

  test(
    'a database failure returns no success and restores owned memory',
    () async {
      final source = owner.sourceIdentity(1)!;
      await database.customStatement(
        'CREATE TRIGGER fail_url BEFORE UPDATE ON profiles BEGIN SELECT RAISE(ABORT, \'synthetic write failure\'); END',
      );
      await expectLater(adopt(source, _new), throwsA(anything));
      expect(container.read(profilesProvider).single.url, _old);
      expect((await database.profilesDao.get(1))?.url, _old);
    },
  );

  test(
    'adoption waits for the database and does not revive a concurrent delete',
    () async {
      final source = owner.sourceIdentity(1)!;
      final entered = Completer<void>();
      final release = Completer<void>();
      final held = database.transaction(() async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      var finished = false;
      final adopting = adopt(source, _new).then((value) {
        finished = true;
        return value;
      });
      await pumpEventQueue();
      expect(finished, isFalse);
      final deleting = owner.del(1);
      release.complete();
      await held;
      expect(await adopting, isNull);
      await deleting;
      expect(await database.profilesDao.get(1), isNull);
      await pumpEventQueue();
      expect(container.read(profilesProvider).map((p) => p.id), isEmpty);
    },
  );

  test(
    'late rotated credential is saved even when its profile was deleted',
    () async {
      final source = owner.sourceIdentity(1)!;
      final called = Completer<void>();
      final response = Completer<(int, String, String?)>();
      var updates = 0;
      final pending = vpsRunKick(
        call: (path, {body, headers = const {}}) {
          called.complete();
          return response.future;
        },
        profile: _profile,
        adopt: (link) => adopt(source, link),
        update: (_) async {
          updates++;
        },
      );
      await called.future;
      await owner.del(1);
      response.complete(await success(''));
      final result = await pending;
      expect(result?.outcome, VpsDeviceOutcome.sourceChanged);
      expect(result?.link, _new);
      expect(updates, 0);
      expect((await vpsLoadKickPending())?.newUrl, _new);
      expect(await database.profilesDao.get(1), isNull);
    },
  );

  test(
    'a failed response journal keeps the returned link without adoption',
    () async {
      vpsDeviceSave = (key, value) async {
        if (key == 'Kick' && value.contains('new_url')) {
          throw StateError('disk full');
        }
        store[key] = value;
      };
      var adopted = false;
      final result = await vpsRunKick(
        call: success,
        profile: _profile,
        adopt: (_) async {
          adopted = true;
          return _profile;
        },
        update: (_) async {},
      );
      expect(result?.outcome, VpsDeviceOutcome.notSaved);
      expect(result?.link, _new);
      expect(adopted, isFalse);
      expect(await vpsLoadKickPending(), isNotNull);
    },
  );

  test('failed request persistence sends no rotation request', () async {
    vpsDeviceSave = (_, _) async => throw StateError('disk full');
    var calls = 0;
    final result = await vpsRunKick(
      call: (path, {body, headers = const {}}) async {
        calls++;
        return success(path);
      },
      profile: _profile,
      adopt: (_) async => _profile,
      update: (_) async {},
    );
    expect(result?.outcome, VpsDeviceOutcome.notSaved);
    expect(calls, 0);
  });

  test(
    'recovery is cleared only after an explicit matching acknowledgement',
    () async {
      final pending = (
        profileId: 1,
        oldUrl: _old,
        requestId: 'REDACTEDrequestidentifier',
        at: DateTime(2026),
        newUrl: _new,
      );
      await vpsSaveKickPending(pending);
      expect(await vpsForgetKickPending('different'), isFalse);
      expect((await vpsLoadKickPending())?.newUrl, _new);
      expect(await vpsForgetKickPending(pending.requestId), isTrue);
      expect(await vpsLoadKickPending(), isNull);
    },
  );

  test('clearing cannot erase a rotation that is still running', () async {
    final called = Completer<void>();
    final response = Completer<(int, String, String?)>();
    final run = vpsRunKick(
      call: (path, {body, headers = const {}}) {
        called.complete();
        return response.future;
      },
      profile: _profile,
      adopt: (_) async => null,
      update: (_) async {},
    );
    await called.future;
    final pending = (await vpsLoadKickPending())!;
    expect(await vpsForgetKickPending(pending.requestId), isFalse);
    response.complete(await success(''));
    await run;
    expect((await vpsLoadKickPending())?.newUrl, _new);
  });

  test(
    'a stored new credential resumes locally without rotating again',
    () async {
      final pending = (
        profileId: 1,
        oldUrl: _old,
        requestId: 'REDACTEDrequest0123456789',
        at: DateTime(2020),
        newUrl: _new,
      );
      await vpsSaveKickPending(pending);
      final source = owner.sourceIdentity(1)!;
      var calls = 0;
      final result = await vpsRunKick(
        call: (path, {body, headers = const {}}) async {
          calls++;
          return success(path);
        },
        profile: _profile,
        resume: pending,
        adopt: (link) => adopt(source, link),
        update: (_) async {},
      );
      expect(result?.switched, isTrue);
      expect(calls, 0);
      expect((await database.profilesDao.get(1))?.url, _new);
      expect(await vpsLoadKickPending(), isNull);
    },
  );

  test(
    'UUID creation is single-flight and retries the same unsaved value',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final saved = <String>[];
      vpsDeviceSave = (key, value) async {
        saved.add(value);
        if (saved.length == 1) {
          entered.complete();
          await release.future;
          throw StateError('failed');
        }
        store[key] = value;
      };
      final first = vpsDeviceId();
      final second = vpsDeviceId();
      final one = expectLater(first, throwsStateError);
      final two = expectLater(second, throwsStateError);
      await entered.future;
      release.complete();
      await Future.wait([one, two]);
      final next = await vpsDeviceId();
      expect(saved, [next, next]);
      expect(store['Id'], next);
    },
  );
}
