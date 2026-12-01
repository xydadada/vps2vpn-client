import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/config/loopback.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

const _store = 'Microsoft.WindowsStore_8wekyb3d8bbwe';
const _mail = 'microsoft.windowscommunicationsapps_8wekyb3d8bbwe';

class _FakeSystem implements LoopbackSystem {
  _FakeSystem({this.started = true, this.fails = false});

  final bool started;
  final bool fails;
  final calls = <(String, bool)>[];

  @override
  Future<List<LoopbackApp>> apps() async {
    if (fails) throw Exception('no powershell');
    return const [
      (name: 'Mail', familyName: _mail),
      (name: 'Store', familyName: _store),
    ];
  }

  @override
  Future<Set<String>> exempt() async => {_store.toLowerCase()};

  @override
  bool set(String familyName, bool exempt) {
    calls.add((familyName, exempt));
    return started;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parsing', () {
    test('reads the exempt names CheckNetIsolation lists', () {
      const output = '''
List Loopback Exempted AppContainers

[1] -----------------------------------------------------------------
    Name: microsoft.windowsstore_8wekyb3d8bbwe
    SID:  S-1-15-2-1609473798-1231923017-684268153-4268514328-882773646-2760585773-1760938157

[2] -----------------------------------------------------------------
    Name: Microsoft.Win32WebViewHost_cw5n1h2txyewy
    SID:  S-1-15-2-1310292540-1029022339-4008023048-2190398717-53961996-4257829345-603366646

OK.
''';
      expect(parseLoopbackExempt(output), {
        'microsoft.windowsstore_8wekyb3d8bbwe',
        'microsoft.win32webviewhost_cw5n1h2txyewy',
      });
      expect(parseLoopbackExempt(''), isEmpty);
    });

    test('reads Get-AppxPackage JSON, one entry per family, sorted', () {
      const json =
          '[{"Name":"Microsoft.WindowsStore","PackageFamilyName":"$_store"},'
          '{"Name":"Microsoft.WindowsStore","PackageFamilyName":"$_store"},'
          '{"Name":"Alpha","PackageFamilyName":"Alpha.App_abcdefghjkmnp"},'
          '{"Name":"Bad","PackageFamilyName":"bad name; calc"},'
          '{"Name":null,"PackageFamilyName":null}]';
      expect(parseAppxPackages(json), [
        (name: 'Alpha', familyName: 'Alpha.App_abcdefghjkmnp'),
        (name: 'Microsoft.WindowsStore', familyName: _store),
      ]);
    });

    test('reads a lone package, which PowerShell writes as an object', () {
      expect(
        parseAppxPackages('{"Name":"Store","PackageFamilyName":"$_store"}'),
        [(name: 'Store', familyName: _store)],
      );
      expect(parseAppxPackages(''), isEmpty);
    });

    test('builds CheckNetIsolation arguments only for a family name', () {
      expect(loopbackArguments(_store, true), 'LoopbackExempt -a -n=$_store');
      expect(loopbackArguments(_store, false), 'LoopbackExempt -d -n=$_store');
      for (final bad in [
        '',
        'store',
        '$_store -d -n=other_8wekyb3d8bbwe',
        '$_store"',
        'a&calc_8wekyb3d8bbwe',
      ]) {
        expect(() => loopbackArguments(bad, true), throwsArgumentError);
      }
    });
  });

  group('LoopbackView', () {
    Future<_FakeSystem> pumpView(
      WidgetTester tester,
      _FakeSystem system,
    ) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [loopbackSystemProvider.overrideWithValue(system)],
      );
      addTearDown(container.dispose);
      globalState.container = container;
      container
          .read(viewSizeProvider.notifier)
          .update((_) => const Size(1000, 900));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const TestApp(child: LoopbackView()),
        ),
      );
      await tester.pump();
      await tester.pump();
      return system;
    }

    testWidgets('lists the apps with their exemption checked', (tester) async {
      await pumpView(tester, _FakeSystem());
      expect(find.text('Mail'), findsOneWidget);
      expect(find.text('Store'), findsOneWidget);
      expect(find.text(currentAppLocalizations.loopbackDesc), findsOneWidget);
    });

    testWidgets('a tap asks Windows to change that app', (tester) async {
      final system = await pumpView(tester, _FakeSystem());
      await tester.tap(find.text('Mail'));
      await tester.pump();
      await tester.tap(find.text('Store'));
      await tester.pump();
      expect(system.calls, [(_mail, true), (_store, false)]);
      // The change shows at once, and a second tap undoes it.
      await tester.tap(find.text('Mail'));
      await tester.pump();
      expect(system.calls.last, (_mail, false));
    });

    testWidgets('a change Windows did not start leaves the check as it was', (
      tester,
    ) async {
      final system = await pumpView(tester, _FakeSystem(started: false));
      await tester.tap(find.text('Mail'));
      await tester.pump();
      await tester.tap(find.text('Mail'));
      await tester.pump();
      expect(system.calls, [(_mail, true), (_mail, true)]);
    });

    testWidgets('no apps, or a failed read, shows the empty state', (
      tester,
    ) async {
      await pumpView(tester, _FakeSystem(fails: true));
      expect(find.text(currentAppLocalizations.loopbackNoApps), findsOneWidget);
    });
  });
}
