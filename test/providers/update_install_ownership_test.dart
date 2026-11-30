import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/update_install.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_paths.dart';
import '../helpers/test_app.dart';

class _Installer extends UpdateInstaller {
  _Installer({this.android = false});

  final bool android;
  late final verified = Completer<bool>();
  late final package = Completer<int?>();
  final checks = <String>[];
  final launches = <String>[];
  final order = <String>[];
  var holdable = true;

  @override
  bool get isAndroid => android;

  @override
  Future<bool> verify(String path) {
    checks.add(path);
    order.add('verify');
    return verified.future;
  }

  @override
  Future<int?> installPackage(String path) {
    launches.add(path);
    return package.future;
  }

  @override
  bool runWindows(String path) {
    launches.add(path);
    order.add('launch');
    return true;
  }

  @override
  Object? hold(String path) {
    order.add('hold');
    return holdable ? path : null;
  }

  @override
  void release(Object held) => order.add('release');
}

class _Exit extends SystemAction {
  var calls = 0;

  @override
  void build() {}

  @override
  Future<void> handleExit([bool needSave = true]) async => calls++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ready = UpdateReady('1.0.9', 'fixture-setup.exe');
  const newer = UpdateReady('1.0.10', 'newer-setup.exe');
  late Directory dir;
  late String updatePath;
  late _Exit exit;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('update-ownership-');
    await useAppPaths(dir);
    updatePath = await appPath.updateDirPath;
    exit = _Exit();
  });
  tearDown(() => dir.delete(recursive: true));

  ProviderContainer containerFor(_Installer installer, {bool dispose = true}) {
    final container = ProviderContainer(
      overrides: [
        updateInstallerProvider.overrideWithValue(installer),
        systemActionProvider.overrideWith(() => exit),
      ],
    );
    if (dispose) addTearDown(container.dispose);
    globalState.container = container;
    container.read(updateDownloadStateProvider.notifier).value = ready;
    return container;
  }

  test('one current Windows verification produces one launch', () async {
    final installer = _Installer();
    final container = containerFor(installer);
    final action = container.read(commonActionProvider.notifier);
    final pending = action.installUpdate();
    await action.installUpdate();
    expect(installer.checks, [ready.path]);
    expect(installer.launches, isEmpty);
    installer.verified.complete(true);
    await pending;
    expect(installer.launches, [ready.path]);
    expect(exit.calls, 1);
  });

  test('the installer stays held from check to launch', () async {
    final installer = _Installer();
    final container = containerFor(installer);
    final pending = container
        .read(commonActionProvider.notifier)
        .installUpdate();
    installer.verified.complete(true);
    await pending;
    expect(installer.order, ['hold', 'verify', 'launch', 'release']);
  });

  testWidgets('an installer that cannot be held is not checked or launched', (
    tester,
  ) async {
    final installer = _Installer()..holdable = false;
    final container = containerFor(installer);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('en'), child: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
    final pending = container
        .read(commonActionProvider.notifier)
        .installUpdate();
    await tester.pumpAndSettle();
    expect(installer.order, ['hold']);
    expect(container.read(updateDownloadStateProvider), same(ready));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await pending;
    expect(tester.takeException(), isNull);
  });

  for (final answer in [true, false]) {
    test('stale verification $answer preserves the replacement', () async {
      final installer = _Installer();
      final container = containerFor(installer);
      final pending = container
          .read(commonActionProvider.notifier)
          .installUpdate();
      container.read(updateDownloadStateProvider.notifier).value = newer;
      installer.verified.complete(answer);
      await pending;
      expect(container.read(updateDownloadStateProvider), same(newer));
      expect(installer.launches, isEmpty);
      expect(exit.calls, 0);
    });
  }

  test('disposing the provider stops verification from launching', () async {
    final installer = _Installer();
    final container = containerFor(installer, dispose: false);
    final pending = container
        .read(commonActionProvider.notifier)
        .installUpdate();
    container.dispose();
    installer.verified.complete(true);
    await pending;
    expect(installer.launches, isEmpty);
  });

  test('discarding ready state while checking prevents installation', () async {
    final installer = _Installer();
    final container = containerFor(installer);
    final action = container.read(commonActionProvider.notifier);
    final pending = action.installUpdate();
    await action.discardUpdate();
    installer.verified.complete(true);
    await pending;
    expect(installer.launches, isEmpty);
    expect(container.read(updateDownloadStateProvider), isNull);
  });

  for (final status in [0, 1]) {
    test('late Android status $status cannot clear a new download', () async {
      final installer = _Installer(android: true);
      final container = containerFor(installer);
      final action = container.read(commonActionProvider.notifier);
      final pending = action.installUpdate();
      installer.verified.complete(true);
      await Future<void>.delayed(Duration.zero);
      await action.installUpdate();
      expect(installer.checks, [ready.path]);
      expect(installer.launches, [ready.path]);
      final folder = await Directory(await appPath.updateDirPath).create();
      final file = await File(
        '${folder.path}/new-download.apk',
      ).writeAsString('keep');
      container.read(updateDownloadStateProvider.notifier).value = newer;
      installer.package.complete(status);
      await pending;
      expect(container.read(updateDownloadStateProvider), same(newer));
      expect(await file.readAsString(), 'keep');
      expect(exit.calls, 0);
    });
  }

  testWidgets('current rejection clears its state but keeps unrelated files', (
    tester,
  ) async {
    final installer = _Installer();
    final container = containerFor(installer);
    final folder = Directory(updatePath)..createSync();
    final file = File('${folder.path}/other.apk')..writeAsStringSync('keep');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(locale: Locale('en'), child: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
    final pending = container
        .read(commonActionProvider.notifier)
        .installUpdate();
    installer.verified.complete(false);
    await tester.pumpAndSettle();
    expect(container.read(updateDownloadStateProvider), isNull);
    expect(installer.launches, isEmpty);
    expect(file.readAsStringSync(), 'keep');
    expect(find.textContaining('failed its check'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await pending;
    expect(tester.takeException(), isNull);
  });
}
