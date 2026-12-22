import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/database/database.dart' as db;
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:yaml/yaml.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _MockCoreHandlerInterface extends Mock implements CoreHandlerInterface {}

class _RouteAdapter implements HttpClientAdapter {
  _RouteAdapter(this.answer);

  ResponseBody Function() answer;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    return answer();
  }

  @override
  void close({bool force = false}) {}
}

class _UrlAdapter implements HttpClientAdapter {
  _UrlAdapter(this.answer);

  final Future<String> Function(String uri) answer;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(await answer(options.uri.toString()), 200);

  @override
  void close({bool force = false}) {}
}

ResponseBody _refused() => throw const SocketException('Connection refused');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory home;
  late _MockCoreHandlerInterface core;
  late ProviderContainer container;

  setUpAll(() async {
    loadAppLocalizations(const Locale('en'));
    home = Directory.systemTemp.createTempSync('flclash-profiles-action-');
    await useAppPaths(home);
  });

  tearDownAll(() {
    if (home.existsSync()) home.deleteSync(recursive: true);
  });

  setUp(() {
    core = _MockCoreHandlerInterface();
    when(() => core.validateConfig(any())).thenAnswer((_) async => null);
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
      ],
    );
    addTearDown(container.dispose);
    globalState.container = container;
  });

  void decodesTo(String link, List<Map<String, dynamic>> proxies) {
    when(
      () => core.decodeShareLinks([link]),
    ).thenAnswer((_) async => [proxies]);
  }

  Future<void> pumpHost(WidgetTester tester) async {
    const size = Size(1200, 1000);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container.read(viewSizeProvider.notifier).value = size;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: SizedBox()),
      ),
    );
  }

  Future<List<Map>> savedProxies(Profile profile) async {
    final config = loadYaml(await (await profile.file).readAsString()) as Map;
    return [for (final proxy in config['proxies'] as List) proxy as Map];
  }

  test('a file goes to the Core only after a start in progress ends '
      '(it has no home to read from before)', () async {
    final status = container.read(coreStatusProvider.notifier);
    status.value = CoreStatus.connecting;
    final validated = container
        .read(profilesActionProvider.notifier)
        .validateConfigWithData(utf8.encode('mixed-port: 7890\n'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    verifyNever(() => core.validateConfig(any()));
    status.value = CoreStatus.connected;
    expect(await validated, isNull);
    verify(() => core.validateConfig(any())).called(1);
  });

  test('a Core that never finishes starting holds an import back only so '
      'long', () async {
    final wait = ProfilesAction.coreStartWait;
    ProfilesAction.coreStartWait = const Duration(milliseconds: 50);
    addTearDown(() => ProfilesAction.coreStartWait = wait);
    container.read(coreStatusProvider.notifier).value = CoreStatus.connecting;
    expect(
      await container
          .read(profilesActionProvider.notifier)
          .validateConfigWithData(utf8.encode('mixed-port: 7890\n')),
      isNull,
    );
    verify(() => core.validateConfig(any())).called(1);
  });

  test(
    'source-only refresh refuses an edited credential before fetching',
    () async {
      final owner = container.read(profilesProvider.notifier);
      const old = Profile(
        id: 1,
        type: ProfileType.url,
        url: 'https://example.com/old',
        autoUpdateDuration: Duration.zero,
      );
      owner.put(old.copyWith(url: 'https://example.com/new'));
      await expectLater(
        container
            .read(profilesActionProvider.notifier)
            .refreshProfileSource(old),
        throwsStateError,
      );
      expect(
        container.read(profilesProvider).single.url,
        'https://example.com/new',
      );
      verifyNever(() => core.validateConfig(any()));
    },
  );

  for (final switches in [null, 0, 1, 2]) {
    test(
      switches == null
          ? 'link import keeps the subscription in use unless told to switch'
          : 'link import respects $switches selection changes during download',
      () async {
        final started = Completer<void>();
        final response = Completer<String>();
        final adapter = _UrlAdapter((_) {
          started.complete();
          return response.future;
        });
        final clashAdapter = request.clashDio.httpClientAdapter;
        final directAdapter = request.directDio.httpClientAdapter;
        addTearDown(() {
          request.clashDio.httpClientAdapter = clashAdapter;
          request.directDio.httpClientAdapter = directAdapter;
        });
        request
          ..attach(container.read)
          ..clashDio.httpClientAdapter = adapter
          ..directDio.httpClientAdapter = adapter;
        final action = container.read(profilesActionProvider.notifier);
        final first = Profile.normal(label: 'First');
        final second = Profile.normal(label: 'Second');
        container.listen(currentProfileIdProvider, (_, _) {});
        action.putProfile(first);
        action.putProfile(second);
        const link = 'https://sub.example.invalid/import';
        final importing = action.addProfileFromLink(
          link,
          use: switches != null,
        );
        await started.future;
        final selection = container.read(currentProfileIdProvider.notifier);
        if ((switches ?? 0) > 0) selection.value = second.id;
        if ((switches ?? 0) > 1) selection.value = first.id;
        response.complete('proxies: [imported]');
        await importing;
        final imported = container
            .read(profilesProvider)
            .singleWhere((p) => p.url == link);
        expect(
          await (await imported.file).readAsString(),
          'proxies: [imported]',
        );
        expect(
          container.read(currentProfileIdProvider),
          switches == null
              ? first.id
              : [imported.id, second.id, first.id][switches],
        );
      },
    );
  }

  group('addProfileFromLink with a share link', () {
    test('saves a file profile named after the proxy it holds', () async {
      const link = 'vless://id@hk.example.com:443#HK';
      decodesTo(link, [
        {'name': 'HK', 'type': 'vless', 'server': 'hk.example.com'},
      ]);

      final imported = await container
          .read(profilesActionProvider.notifier)
          .importProfileFromLink(link);

      final profile = container.read(profilesProvider).single;
      expect(imported, same(profile));
      expect(profile.type, ProfileType.file);
      expect(profile.url, isEmpty);
      expect(profile.label, 'HK');
      expect(await savedProxies(profile), [
        {'name': 'HK', 'type': 'vless', 'server': 'hk.example.com'},
      ]);
      verify(() => core.validateConfig(any())).called(1);
    });

    test('names an unnamed proxy after its server', () async {
      const link = 'ss://YWVzLTEyOC1nY206cGFzcw@ss.example.com:8388';
      decodesTo(link, [
        {'name': '', 'type': 'ss', 'server': 'ss.example.com'},
      ]);

      await container
          .read(profilesActionProvider.notifier)
          .addProfileFromLink(link, label: 'Mine');

      final profile = container.read(profilesProvider).single;
      expect(profile.label, 'Mine');
      expect((await savedProxies(profile)).single['name'], 'ss.example.com');
    });

    test('moves a proxy off a name mihomo reserves', () async {
      const link = 'trojan://pass@t.example.com:443#DIRECT';
      decodesTo(link, [
        {'name': 'DIRECT', 'type': 'trojan', 'server': 't.example.com'},
      ]);

      await container
          .read(profilesActionProvider.notifier)
          .addProfileFromLink(link);

      final profile = container.read(profilesProvider).single;
      expect((await savedProxies(profile)).single['name'], 'DIRECT-01');
    });

    testWidgets('reports a link no proxy can be read from and adds nothing', (
      tester,
    ) async {
      const link = 'vmess://not-base64';
      decodesTo(link, const []);
      await pumpHost(tester);

      await container
          .read(profilesActionProvider.notifier)
          .addProfileFromLink(link);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(find.text(currentAppLocalizations.shareLinksInvalid), findsOne);
      expect(container.read(profilesProvider), isEmpty);
      verifyNever(() => core.validateConfig(any()));
    });
  });

  group('addProfilesFromLinks with share links', () {
    const links = [
      'vless://id@hk.example.com:443#HK',
      'trojan://pass@hk2.example.com:443#HK',
      'ss://YWVzLTEyOC1nY206cGFzcw@ss.example.com:8388',
    ];

    test('makes one profile of all their proxies', () async {
      when(() => core.decodeShareLinks(links)).thenAnswer(
        (_) async => [
          [
            {'name': 'HK', 'type': 'vless', 'server': 'hk.example.com'},
          ],
          [
            {'name': 'HK', 'type': 'trojan', 'server': 'hk2.example.com'},
          ],
          [
            {'name': '', 'type': 'ss', 'server': 'ss.example.com'},
          ],
        ],
      );

      await container
          .read(profilesActionProvider.notifier)
          .addProfilesFromLinks(links);

      final profile = container.read(profilesProvider).single;
      expect(profile.type, ProfileType.file);
      expect(
        profile.label,
        currentAppLocalizations.proxiesProfileLabel('HK', 3),
      );
      expect(
        [for (final proxy in await savedProxies(profile)) proxy['name']],
        ['HK', 'HK-01', 'ss.example.com'],
      );
      verify(() => core.decodeShareLinks(links)).called(1);
    });

    testWidgets('names the link no proxy can be read from and adds nothing', (
      tester,
    ) async {
      when(() => core.decodeShareLinks(links)).thenAnswer(
        (_) async => [
          [
            {'name': 'HK', 'type': 'vless', 'server': 'hk.example.com'},
          ],
          const [],
          [
            {'name': '', 'type': 'ss', 'server': 'ss.example.com'},
          ],
        ],
      );
      await pumpHost(tester);

      await container
          .read(profilesActionProvider.notifier)
          .addProfilesFromLinks(links);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      final l10n = currentAppLocalizations;
      expect(
        find.text(
          l10n.failedItem(links.first, l10n.shareLinkUnreadable(links[1])),
        ),
        findsOne,
      );
      expect(container.read(profilesProvider), isEmpty);
      verifyNever(() => core.validateConfig(any()));
    });
  });

  test('a first download a setup asks for waits behind a URL change and '
      'keeps it', () async {
    final answers = <String, Completer<String>>{
      'https://sub.example.com/new': Completer(),
    };
    final fetched = <String>[];
    final adapter = _UrlAdapter((uri) {
      fetched.add(uri);
      return answers[uri]!.future;
    });
    final clashAdapter = request.clashDio.httpClientAdapter;
    final directAdapter = request.directDio.httpClientAdapter;
    addTearDown(() {
      request.clashDio.httpClientAdapter = clashAdapter;
      request.directDio.httpClientAdapter = directAdapter;
    });
    request
      ..attach(container.read)
      ..clashDio.httpClientAdapter = adapter
      ..directDio.httpClientAdapter = adapter;
    final action = container.read(profilesActionProvider.notifier);
    final first = Profile.normal(
      label: 'Sub',
      url: 'https://sub.example.com/old',
    );
    container.read(profilesProvider.notifier).put(first);

    final edit = action.changeProfileSource(
      first.copyWith(url: 'https://sub.example.com/new'),
    );
    await pumpEventQueue();
    final setup = action.downloadMissingProfile(first);
    answers['https://sub.example.com/new']!.complete('proxies: [new]');
    await edit;
    final used = await setup;

    expect(fetched, ['https://sub.example.com/new']);
    expect(used?.url, 'https://sub.example.com/new');
    final saved = container.read(profilesProvider).getProfile(first.id)!;
    expect(saved.url, 'https://sub.example.com/new');
    expect(await (await saved.file).readAsString(), 'proxies: [new]');
  });

  test('a refresh queued with the old link never brings it back', () async {
    final fetched = <String>[];
    final adapter = _UrlAdapter((uri) async {
      fetched.add(uri);
      return 'proxies: [${uri.split('/').last}]';
    });
    final clashAdapter = request.clashDio.httpClientAdapter;
    final directAdapter = request.directDio.httpClientAdapter;
    addTearDown(() {
      request.clashDio.httpClientAdapter = clashAdapter;
      request.directDio.httpClientAdapter = directAdapter;
    });
    request
      ..attach(container.read)
      ..clashDio.httpClientAdapter = adapter
      ..directDio.httpClientAdapter = adapter;
    final action = container.read(profilesActionProvider.notifier);
    final old = Profile.normal(
      label: 'Sub',
      url: 'https://sub.example.com/old',
    );
    container.read(profilesProvider.notifier).put(old);

    final edit = action.changeProfileSource(
      old.copyWith(url: 'https://sub.example.com/new'),
    );
    final refresh = action.updateProfile(old); // captured before the edit
    await edit;
    await refresh;

    expect(fetched, [
      'https://sub.example.com/new',
      'https://sub.example.com/new',
    ]);
    final saved = container.read(profilesProvider).getProfile(old.id)!;
    expect(saved.url, 'https://sub.example.com/new');
    expect(await (await saved.file).readAsString(), 'proxies: [new]');
  });

  testWidgets(
    'update all reports failures and still refreshes later subscriptions',
    (tester) async {
      await pumpHost(tester);
      final first = Profile.normal(
        label: 'First',
        url: 'https://sub.example.invalid/old',
      );
      final last = Profile.normal(
        label: 'Last',
        url: 'https://sub.example.invalid/current',
      );
      container.read(profilesProvider.notifier)
        ..put(first)
        ..put(Profile.normal(label: 'Local'))
        ..put(last);
      final fetched = <String>[];
      final adapter = _UrlAdapter((url) async {
        fetched.add(url);
        return url == first.url ? '' : 'proxies: [current]';
      });
      final clashAdapter = request.clashDio.httpClientAdapter;
      final directAdapter = request.directDio.httpClientAdapter;
      addTearDown(() {
        request.clashDio.httpClientAdapter = clashAdapter;
        request.directDio.httpClientAdapter = directAdapter;
      });
      request
        ..attach(container.read)
        ..clashDio.httpClientAdapter = adapter
        ..directDio.httpClientAdapter = adapter;
      final action = container.read(profilesActionProvider.notifier);
      await tester.runAsync(action.updateProfiles);
      await tester.pump();
      final l10n = currentAppLocalizations;
      expect(fetched, [first.url, last.url]);
      expect(
        find.text(l10n.failedItem('First', l10n.subscriptionEmpty)),
        findsOne,
      );
      expect(
        container.read(profilesProvider).getProfile(last.id)?.lastUpdateDate,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  group('profile file commit', () {
    late Profile original;
    late Profiles owner;
    late ProfilesAction actions;
    late Completer<String> validating;
    late Completer<String?> release;

    setUp(() {
      final clashAdapter = request.clashDio.httpClientAdapter;
      final directAdapter = request.directDio.httpClientAdapter;
      addTearDown(() {
        request.clashDio.httpClientAdapter = clashAdapter;
        request.directDio.httpClientAdapter = directAdapter;
      });
      final adapter = _UrlAdapter((_) async => 'proxies: [stale]');
      request
        ..attach(container.read)
        ..clashDio.httpClientAdapter = adapter
        ..directDio.httpClientAdapter = adapter;
      original = Profile.normal(
        label: 'Sub',
        url: 'https://sub.example.invalid/old',
      );
      owner = container.read(profilesProvider.notifier)..put(original);
      actions = container.read(profilesActionProvider.notifier);
      validating = Completer();
      release = Completer();
      when(() => core.validateConfig(any())).thenAnswer((call) {
        validating.complete(call.positionalArguments.single as String);
        return release.future;
      });
    });

    test('an older refresh cannot replace the new source file', () async {
      final file = await original.file;
      final refresh = actions.updateProfileApplied(original);
      final tmp = await validating.future;
      final moved = original.copyWith(url: 'https://sub.example.invalid/new');
      owner.put(moved);
      await file.writeAsString('proxies: [current]');
      release.complete(null);
      expect(await refresh, isFalse);
      expect(container.read(profilesProvider).single, moved);
      expect(await file.readAsString(), 'proxies: [current]');
      expect(await File(tmp).exists(), isFalse);
    });

    Future<ProviderContainer> withDatabase() async {
      final database = db.Database(NativeDatabase.memory());
      db.database = database;
      addTearDown(database.close);
      await database.profiles.put(original.toCompanion());
      final real = ProviderContainer(
        overrides: [
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
        ],
      );
      addTearDown(real.dispose);
      real.listen(profilesProvider, (_, _) {});
      await pumpEventQueue();
      request.attach(real.read);
      return real;
    }

    test(
      'a queued edit cannot replace an adopted credential or its metadata',
      () async {
        final real = await withDatabase();
        final current = real.read(profilesProvider.notifier);
        final action = real.read(profilesActionProvider.notifier);
        final file = await original.file;
        await file.writeAsString('proxies: [current]');
        final refresh = action.updateProfileApplied(original);
        await validating.future;
        final edit = action.changeProfileSource(
          original.copyWith(
            url: 'https://sub.example.invalid/candidate',
            label: 'Stale',
          ),
        );
        current.put(original.copyWith(label: 'Renamed'));
        final moved = await current.adoptUrl(
          id: original.id,
          source: current.sourceIdentity(original.id)!,
          oldUrl: original.url,
          newUrl: 'https://sub.example.invalid/adopted',
        );
        expect(moved?.label, 'Renamed');
        when(() => core.validateConfig(any())).thenAnswer((_) async => null);
        release.complete(null);
        expect(await refresh, isFalse);
        expect(await edit, isFalse);
        expect(real.read(profilesProvider).single, moved);
        expect(await db.database.profilesDao.get(original.id), moved);
        expect(await file.readAsString(), 'proxies: [current]');
        verify(() => core.validateConfig(any())).called(1);
      },
    );

    for (final accepted in [true, false]) {
      test('a queued source edit keeps later edits when the link is '
          '${accepted ? 'accepted' : 'rejected'}', () async {
        final real = await withDatabase();
        final current = real.read(profilesProvider.notifier);
        final action = real.read(profilesActionProvider.notifier);
        final refresh = action.updateProfileApplied(original);
        await validating.future;
        final candidate = original.copyWith(
          url: 'https://sub.example.invalid/candidate',
          label: 'Earlier',
          autoUpdate: false,
        );
        final edit = action.changeProfileSource(candidate);
        current.put(
          original.copyWith(
            label: 'Renamed',
            selectedMap: {'GLOBAL': 'Manual'},
            autoUpdateDuration: const Duration(hours: 7),
            userAutoUpdateDuration: true,
          ),
        );
        when(
          () => core.validateConfig(any()),
        ).thenAnswer((_) async => accepted ? null : 'invalid replacement');
        when(() => core.convertProxies(any())).thenAnswer((_) async => []);
        final result = accepted
            ? expectLater(edit, completion(isTrue))
            : expectLater(edit, throwsA(isA<MessageException>()));
        release.complete(null);
        expect(await refresh, isTrue);
        await result;
        await pumpEventQueue();
        final saved = (await db.database.profilesDao.get(original.id))!;
        expect(saved.url, accepted ? candidate.url : original.url);
        expect(saved.label, 'Renamed');
        expect(saved.selectedMap['GLOBAL'], 'Manual');
        expect(saved.autoUpdateDuration, const Duration(hours: 7));
        expect(saved.userAutoUpdateDuration, isTrue);
        expect(saved.autoUpdate, isFalse);
        expect(saved.lastUpdateDate, isNotNull);
        expect(real.read(profilesProvider).single, saved);
      });
    }

    test('a queued edit cannot revive a deleted subscription', () async {
      final refresh = actions.updateProfileApplied(original);
      await validating.future;
      final edit = actions.changeProfileSource(
        original.copyWith(url: 'https://sub.example.invalid/candidate'),
      );
      await owner.del(original.id);
      release.complete(null);
      expect(await refresh, isFalse);
      expect(await edit, isFalse);
      expect(container.read(profilesProvider), isEmpty);
      expect(await original.waitsForFirstDownload, isTrue);
    });

    test(
      'the last of two explicit changes wins while the first validates',
      () async {
        final real = await withDatabase();
        final action = real.read(profilesActionProvider.notifier);
        final first = action.changeProfileSource(
          original.copyWith(url: 'https://sub.example.invalid/first'),
        );
        await validating.future;
        final latest = original.copyWith(
          url: 'https://sub.example.invalid/latest',
        );
        final second = action.changeProfileSource(latest);
        when(() => core.validateConfig(any())).thenAnswer((_) async => null);
        release.complete(null);
        expect(await first, isFalse);
        expect(await second, isTrue);
        expect(real.read(profilesProvider).single.url, latest.url);
        await pumpEventQueue();
        expect(
          (await db.database.profilesDao.get(original.id))?.url,
          latest.url,
        );
      },
    );

    test('switching from A to B and back invalidates the old file', () async {
      final real = await withDatabase();
      final current = real.read(profilesProvider.notifier);
      final file = await original.file;
      await file.writeAsString('proxies: [current]');
      final refresh = real
          .read(profilesActionProvider.notifier)
          .updateProfileApplied(original);
      await validating.future;
      current.put(original.copyWith(url: 'https://sub.example.invalid/new'));
      current.put(original);
      release.complete(null);
      expect(await refresh, isFalse);
      expect(await file.readAsString(), 'proxies: [current]');
      await pumpEventQueue();
    });

    test('a manual file save wins over active and queued downloads', () async {
      final refresh = actions.updateProfileApplied(original);
      final tmp = await validating.future;
      final queued = actions.updateProfileApplied(original);
      final manual = await original
          .copyWith(autoUpdate: false)
          .saveFile(
            utf8.encode('proxies: [manual]'),
            validate: (_, _) async => null,
          );
      actions.putEditedFile(manual);
      when(() => core.validateConfig(any())).thenAnswer((_) async => null);
      release.complete(null);
      expect(await Future.wait([refresh, queued]), [false, false]);
      expect(await File(tmp).exists(), isFalse);
      expect(container.read(profilesProvider).single, manual);
      expect(await (await original.file).readAsString(), 'proxies: [manual]');
      verify(() => core.validateConfig(any())).called(1);

      // An explicit refresh requested after the save can still replace it.
      expect(await actions.updateProfileApplied(manual), isTrue);
      expect(await (await original.file).readAsString(), 'proxies: [stale]');
      expect(container.read(profilesProvider).single.autoUpdate, isFalse);
    });

    for (final issue in [null, 'invalid download']) {
      test(
        'first download yields to a manual save, validation: $issue',
        () async {
          final download = actions.downloadMissingProfile(original);
          await validating.future;
          final manual = await original.saveFile(
            utf8.encode('proxies: [manual]'),
            validate: (_, _) async => null,
          );
          actions.putEditedFile(manual);
          release.complete(issue);
          expect(await download, manual);
          expect(
            await (await original.file).readAsString(),
            'proxies: [manual]',
          );
        },
      );
    }

    test('a zero-byte placeholder is downloaded once and replaced', () async {
      final file = await original.file;
      expect(await file.length(), 0);
      final download = actions.downloadMissingProfile(original);
      await validating.future;
      release.complete(null);
      expect((await download)?.lastUpdateDate, isNotNull);
      expect(await file.readAsString(), 'proxies: [stale]');
      expect(await actions.downloadMissingProfile(original), isNull);
      verify(() => core.validateConfig(any())).called(1);
    });

    test('first download does not recreate a deleted profile file', () async {
      final download = actions.downloadMissingProfile(original);
      final tmp = await validating.future;
      await owner.del(original.id);
      release.complete(null);
      expect(await download, isNull);
      expect(await original.waitsForFirstDownload, isTrue);
      expect(await File(tmp).exists(), isFalse);
    });

    test('a source-only refresh reports a conflict without writing', () async {
      final file = await original.file;
      await file.writeAsString('proxies: [current]');
      final refresh = actions.refreshProfileSource(original);
      await validating.future;
      owner.put(original.copyWith(url: 'https://sub.example.invalid/new'));
      release.complete(null);
      await expectLater(refresh, throwsStateError);
      expect(await file.readAsString(), 'proxies: [current]');
    });

    test(
      'a failed replacement cannot overwrite a newer saved source',
      () async {
        final file = await original.file;
        await file.writeAsString('proxies: [current]');
        final edit = actions.changeProfileSource(
          original.copyWith(url: 'https://sub.example.invalid/candidate'),
        );
        await validating.future;
        owner.put(original.copyWith(url: 'https://sub.example.invalid/new'));
        release.complete(null);
        expect(await edit, isFalse);
        expect(await file.readAsString(), 'proxies: [current]');
      },
    );

    test('metadata edits do not prevent a valid refresh', () async {
      final refresh = actions.updateProfileApplied(original);
      await validating.future;
      owner.put(original.copyWith(label: 'Renamed'));
      release.complete(null);
      expect(await refresh, isTrue);
      expect(container.read(profilesProvider).single.label, 'Renamed');
      expect(await (await original.file).readAsString(), 'proxies: [stale]');
    });
  });

  group('autoUpdateProfiles', () {
    late _RouteAdapter proxied;
    late _RouteAdapter direct;
    late DateTime now;
    late Profile profile;

    setUp(() async {
      final clashAdapter = request.clashDio.httpClientAdapter;
      final directAdapter = request.directDio.httpClientAdapter;
      addTearDown(() {
        request.clashDio.httpClientAdapter = clashAdapter;
        request.directDio.httpClientAdapter = directAdapter;
      });
      proxied = _RouteAdapter(_refused);
      direct = _RouteAdapter(_refused);
      request
        ..attach(container.read)
        ..clashDio.httpClientAdapter = proxied
        ..directDio.httpClientAdapter = direct;
      container.read(runTimeProvider.notifier).value = 1;
      now = DateTime(2026, 11, 20, 8);
      container
          .read(profilesActionProvider.notifier)
          .autoUpdateBackoff
          .now = () =>
          now;
      profile = Profile.normal(label: 'Sub', url: 'https://sub.example.com/t');
      await (await profile.file).writeAsString('proxies: [old]');
      container.read(profilesProvider.notifier).put(profile);
    });

    Future<String> saved() async => (await profile.file).readAsString();

    test('fetches directly when the proxied route is dead', () async {
      direct.answer = () => ResponseBody.fromString('proxies: [new]', 200);

      await container
          .read(profilesActionProvider.notifier)
          .autoUpdateProfiles();

      expect((proxied.calls, direct.calls), (1, 1));
      expect(await saved(), 'proxies: [new]');
      expect(container.read(profilesProvider).single.lastUpdateDate, isNotNull);
    });

    test('does not retry a link the server refuses', () async {
      proxied.answer = () => ResponseBody.fromString('', 403);

      await container
          .read(profilesActionProvider.notifier)
          .autoUpdateProfiles();

      expect((proxied.calls, direct.calls), (1, 0));
      expect(await saved(), 'proxies: [old]');
    });

    test('keeps the last config when the download is empty', () async {
      proxied.answer = () => ResponseBody.fromString(' \r\n', 200);

      await container
          .read(profilesActionProvider.notifier)
          .autoUpdateProfiles();

      expect(await saved(), 'proxies: [old]');
      expect(container.read(profilesProvider).single, profile);
      verifyNever(() => core.validateConfig(any()));
    });

    testWidgets('keeps the last config and says so when both routes fail', (
      tester,
    ) async {
      await pumpHost(tester);
      final action = container.read(profilesActionProvider.notifier);
      final notice = currentAppLocalizations.subscriptionUpdateKeptLast('Sub');

      await tester.runAsync(action.autoUpdateProfiles);
      await tester.pump();

      expect((proxied.calls, direct.calls), (1, 1));
      expect(find.text(notice), findsNothing);

      now = now.add(AutoUpdateBackoff.firstDelay);
      await tester.runAsync(action.autoUpdateProfiles);
      await tester.pump();

      expect((proxied.calls, direct.calls), (2, 2));
      expect(find.text(notice), findsOne);
      expect(await tester.runAsync(saved), 'proxies: [old]');
      expect(container.read(profilesProvider).single, profile);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('backs off after each failure until one succeeds', () async {
      final action = container.read(profilesActionProvider.notifier);

      await action.autoUpdateProfiles();
      await action.autoUpdateProfiles();
      expect(proxied.calls, 1);

      now = now.add(AutoUpdateBackoff.firstDelay);
      await action.autoUpdateProfiles();
      expect(proxied.calls, 2);

      now = now.add(AutoUpdateBackoff.firstDelay);
      await action.autoUpdateProfiles();
      expect(proxied.calls, 2);

      now = now.add(AutoUpdateBackoff.firstDelay);
      direct.answer = () => ResponseBody.fromString('proxies: [new]', 200);
      await action.autoUpdateProfiles();
      expect(proxied.calls, 3);
      expect(action.autoUpdateBackoff.failures(profile.id), 0);
    });
  });
}
