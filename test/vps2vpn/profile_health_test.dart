import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/vps2vpn/profile_health.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../helpers/preferences.dart';
import '../helpers/test_app.dart';

class _LoadingStore extends InMemorySharedPreferencesStore {
  _LoadingStore() : super.empty();
  final loading = Completer<Map<String, Object>>();
  final writes = <String, Object>{};

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) => loading.future;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes[key] = value;
    return true;
  }
}

VpsProfileSnapshot _snap(List<String> nodes) => vpsSnapshotOf(
  utf8.encode(
    jsonEncode({
      'proxies': [
        for (final n in nodes) {'name': n, 'type': 'ss'},
      ],
    }),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final realRead = vpsReadSnapshot;
  tearDown(() => vpsReadSnapshot = realRead);

  test(
    'live changes survive late hydration and are saved for restart',
    () async {
      SharedPreferences.resetStatic();
      final store = _LoadingStore();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(mockPreferences);
      final rebound = preferences.rebind();
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final health = c.read(vpsProfileHealthProvider.notifier);
      health.forget(1);
      health.failed(2, const SocketException('offline'), 'new failure');
      expect(store.writes, isEmpty);
      store.loading.complete({
        'flutter.vpsProfileHealth': jsonEncode({
          '1': const VpsProfileHealth().toJson(),
          '2': const VpsProfileHealth().toJson(),
          '3': const VpsProfileHealth().toJson(),
        }),
      });
      await rebound;
      await Future<void>.delayed(Duration.zero);
      expect(c.read(vpsProfileHealthProvider).keys.toSet(), {2, 3});
      expect(health.of(2)!.error, 'new failure');
      final saved =
          jsonDecode(store.writes['flutter.vpsProfileHealth']! as String)
              as Map;
      expect(saved.keys.toSet(), {'2', '3'});
      expect((saved['2'] as Map)['error'], 'new failure');
      final again = ProviderContainer();
      addTearDown(again.dispose);
      again.read(vpsProfileHealthProvider);
      await Future<void>.delayed(Duration.zero);
      expect(again.read(vpsProfileHealthProvider).keys.toSet(), {2, 3});
      expect(again.read(vpsProfileHealthProvider)[2]!.error, 'new failure');
    },
  );

  test('an update ending after a delete leaves no record', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final health = c.read(vpsProfileHealthProvider.notifier);
    final file = Completer<VpsProfileSnapshot>();
    vpsReadSnapshot = (_) => file.future;
    final late = health.succeeded(7, _snap(['A']));
    health.forget(7);
    file.complete(_snap(['A', 'B']));
    await late;
    health.failed(7, const SocketException('offline'), 'late failure');
    expect(health.of(7), isNull);
    expect(c.read(vpsProfileHealthProvider).containsKey(7), isFalse);
  });

  test('the time stamp in the leading comment is no change', () {
    VpsProfileSnapshot fetched(String at) => vpsSnapshotOf(
      utf8.encode(
        '# vps2vpn Alice - $at\r\n\n'
        '{"proxies": [{"name": "A", "type": "ss"}]}',
      ),
    );
    final first = fetched('2026-12-04 08:15');
    expect(first.nodes, ['A']);
    expect(fetched('2026-12-04 09:40').digest, first.digest);
    expect(
      vpsSnapshotOf(
        utf8.encode(
          '# vps2vpn Alice - 2026-12-04 09:40\n'
          '{"proxies": [{"name": "B", "type": "ss"}]}',
        ),
      ).digest,
      isNot(first.digest),
    );
    // A comment inside the content still counts: only the head is skipped.
    expect(
      vpsSnapshotContent(utf8.encode('# a\nkey: 1\n# b\n')),
      utf8.encode('key: 1\n# b\n'),
    );
    expect(vpsSnapshotContent(utf8.encode('key: 1')), utf8.encode('key: 1'));
    expect(
      vpsSnapshotContent(utf8.encode('\uFEFF# a\n  \nkey: 1')),
      utf8.encode('key: 1'),
    );
  });

  test('reads node names from YAML and from our JSON profile', () {
    final yaml = vpsSnapshotOf(
      utf8.encode(
        'proxies:\n  - name: 台湾\n    type: ss\n  - {name: 日本, type: ss}\n',
      ),
    );
    expect(yaml.nodes, ['台湾', '日本']);
    expect(yaml.digest, isNotNull);
    expect(_snap(['A']).nodes, ['A']);
    expect(vpsSnapshotOf(utf8.encode('proxy-providers: {}')).nodes, isNull);
  });

  test(
    'an update says which nodes it added, or that nothing changed',
    () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final health = c.read(vpsProfileHealthProvider.notifier);
      var file = _snap(['台湾', '日本']);
      vpsReadSnapshot = (_) async => file;
      final before = file;
      file = _snap(['台湾', '日本', '洛杉矶', '新台湾']);
      final h = await health.succeeded(1, before);
      expect(h.ok, isTrue);
      expect(h.changed, isTrue);
      expect(h.added, ['洛杉矶', '新台湾']);
      expect(h.isNew('洛杉矶', DateTime.now()), isTrue);
      expect(h.isNew('台湾', DateTime.now()), isFalse);

      final same = await health.succeeded(1, file);
      expect(same.changed, isFalse);
      expect(same.added, ['洛杉矶', '新台湾']);
    },
  );

  test('failures count up from the first and reset on success', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final health = c.read(vpsProfileHealthProvider.notifier);
    const down = SocketException('Connection refused');
    final first = health.failed(7, down, 'x');
    expect(first.unreachable, isTrue);
    expect(first.failures, 1);
    final second = health.failed(7, down, 'x');
    expect(second.failures, 2);
    expect(second.failingSince, first.failingSince);
    expect(second.deadAt(DateTime.now()), isFalse);
    final third = health.failed(7, down, 'x');
    expect(third.deadAt(DateTime.now().add(vpsDeadAfter)), isTrue);

    vpsReadSnapshot = (_) async => _snap(['A']);
    final ok = await health.succeeded(7, _snap(['A']));
    expect(ok.ok, isTrue);
    expect(ok.failures, 0);
  });

  test('only a server out of reach counts as unreachable', () {
    expect(vpsUnreachable(const SocketException('Failed host lookup')), isTrue);
    expect(vpsUnreachable(TimeoutException('operation')), isTrue);
    expect(vpsUnreachable(Exception('connection timed out')), isFalse);
    expect(vpsUnreachable(Exception('HTTP 403 Forbidden')), isFalse);
    final request = RequestOptions(path: 'https://example.com/');
    expect(
      vpsUnreachable(
        DioException(
          requestOptions: request,
          type: DioExceptionType.connectionTimeout,
        ),
      ),
      isTrue,
    );
    expect(
      vpsUnreachable(
        DioException(
          requestOptions: request,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: request, statusCode: 503),
          message: 'timeout connecting to upstream',
        ),
      ),
      isFalse,
    );
    expect(
      vpsUnreachable(
        DioException(
          requestOptions: request,
          type: DioExceptionType.cancel,
          message: 'connection timed out',
        ),
      ),
      isFalse,
    );
  });

  for (final language in ['en', 'zh']) {
    testWidgets('failure copy does not assert usable nodes in $language', (
      tester,
    ) async {
      final cases = [
        const VpsProfileHealth(ok: false, unreachable: true, failures: 1),
        VpsProfileHealth(
          ok: false,
          unreachable: true,
          failures: 2,
          failingSince: DateTime.now().subtract(const Duration(hours: 2)),
        ),
        VpsProfileHealth(
          ok: false,
          unreachable: true,
          failures: 4,
          failingSince: DateTime.now().subtract(const Duration(days: 4)),
        ),
        const VpsProfileHealth(ok: false, error: 'HTTP 403'),
      ];
      for (final health in cases) {
        late String text;
        await tester.pumpWidget(
          TestApp(
            locale: Locale(language),
            child: Builder(
              builder: (context) {
                text = vpsFailingText(context, health)!;
                return Text(text);
              },
            ),
          ),
        );
        expect(
          text,
          contains(
            language == 'en'
                ? 'node availability has not been verified'
                : '节点可用性尚未验证',
          ),
        );
        expect(
          text,
          isNot(contains(language == 'en' ? 'nodes still work' : '现有节点仍可使用')),
        );
      }
    });
  }

  test('HTTP and transport failures do not share an unreachable streak', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final health = c.read(vpsProfileHealthProvider.notifier);
    const down = SocketException('network unreachable');
    health.failed(1, down, 'offline');
    health.failed(1, down, 'offline');
    final rejected = health.failed(1, Exception('HTTP 403'), 'rejected');
    expect(rejected.failures, 1);
    expect(rejected.unreachable, isFalse);
    final after = health.failed(1, down, 'offline');
    expect(after.failures, 1);
    expect(after.deadAt(DateTime.now().add(vpsDeadAfter)), isFalse);
    const http = VpsProfileHealth(ok: false, failures: 10);
    expect(http.deadAt(DateTime.now().add(vpsDeadAfter)), isFalse);
    final longHttp = VpsProfileHealth(
      ok: false,
      failures: 10,
      failingSince: DateTime(2020),
    );
    expect(longHttp.deadAt(DateTime(2026)), isFalse);
  });

  test(
    'legacy records do not assert a classified historical failure streak',
    () {
      final h = VpsProfileHealth.fromJson({
        'ok': false,
        'unreachable': true,
        'failures': 10,
        'failingSince': DateTime(2020).millisecondsSinceEpoch,
        'changed': true,
      });
      expect(h.failures, 0);
      expect(h.failingSince, isNull);
      expect(h.changeKnown, isFalse);
      expect(h.nodesKnown, isFalse);
      expect(h.deadAt(DateTime(2026)), isFalse);
    },
  );

  testWidgets('missing digests are unknown rather than changed or unchanged', (
    tester,
  ) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    vpsReadSnapshot = (_) async => (nodes: null, digest: null);
    final h = await c
        .read(vpsProfileHealthProvider.notifier)
        .succeeded(1, _snap(['A']));
    expect(h.ok, isTrue);
    expect(h.changeKnown, isFalse);
    expect(h.changed, isFalse);
    expect(h.nodesKnown, isFalse);
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('en'),
        child: Builder(
          builder: (context) =>
              Text(vpsUpdateResultText(context, 'Example', h)),
        ),
      ),
    );
    expect(
      find.text('"Example" updated; content changes could not be compared'),
      findsOneWidget,
    );
    expect(find.textContaining('nothing changed'), findsNothing);
  });

  testWidgets('readable provider-only bytes do not claim equal node lists', (
    tester,
  ) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final before = vpsSnapshotOf(utf8.encode('proxy-providers: {}\nrules: []'));
    vpsReadSnapshot = (_) async => vpsSnapshotOf(
      utf8.encode('proxy-providers: {}\nrules: [MATCH,DIRECT]'),
    );
    final h = await c
        .read(vpsProfileHealthProvider.notifier)
        .succeeded(1, before);
    expect(h.changeKnown, isTrue);
    expect(h.changed, isTrue);
    expect(h.nodesKnown, isFalse);
    await tester.pumpWidget(
      TestApp(
        locale: const Locale('zh'),
        child: Builder(
          builder: (context) =>
              Text(vpsUpdateResultText(context, 'Example', h)),
        ),
      ),
    );
    expect(find.text('「Example」已更新，节点变化未能核对'), findsOneWidget);
    expect(find.textContaining('节点没有增减'), findsNothing);
  });

  test(
    'known unchanged bytes preserve evidence and recent added tags',
    () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final after = _snap(['A', 'B']);
      vpsReadSnapshot = (_) async => after;
      final changed = await c
          .read(vpsProfileHealthProvider.notifier)
          .succeeded(1, _snap(['A']));
      expect(changed.nodesKnown, isTrue);
      final same = await c
          .read(vpsProfileHealthProvider.notifier)
          .succeeded(1, after);
      expect(same.changeKnown, isTrue);
      expect(same.changed, isFalse);
      expect(same.isNew('B', DateTime.now()), isTrue);
      expect(VpsProfileHealth.fromJson(same.toJson()).changeKnown, isTrue);
    },
  );

  test('round-trips through its saved form', () {
    final h = VpsProfileHealth(
      at: DateTime.fromMillisecondsSinceEpoch(1000),
      ok: false,
      error: 'e',
      unreachable: true,
      failingSince: DateTime.fromMillisecondsSinceEpoch(500),
      failures: 3,
      added: const ['A'],
    );
    final back = VpsProfileHealth.fromJson(h.toJson());
    expect(back.failures, 3);
    expect(back.failingSince, h.failingSince);
    expect(back.added, ['A']);
    expect(back.unreachable, isTrue);
  });
}
