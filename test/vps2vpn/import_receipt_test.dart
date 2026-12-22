import 'dart:async';

import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

Profile _profile(int id, String link) =>
    Profile(id: id, url: link, autoUpdateDuration: const Duration(hours: 1));

class _Imports extends ProfilesAction {
  late final receipt = Completer<Profile?>();
  final links = <String>[];

  @override
  void build() {}

  @override
  Future<Profile?> importProfileFromLink(
    String link, {
    String? label,
    String ageSecretKey = '',
    bool use = false,
  }) async {
    links.add(link);
    final profile = await receipt.future;
    if (profile != null) ref.read(profilesProvider.notifier).put(profile);
    return profile;
  }

  final sources = <Profile>[];
  Future<bool> Function(Profile)? replace;

  @override
  Future<bool> changeProfileSource(
    Profile profile, {
    bool showLoading = false,
  }) async {
    sources.add(profile);
    if (replace != null) return replace!(profile);
    ref.read(profilesProvider.notifier).put(profile);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Imports imports;
  late ProviderContainer container;
  String? clipboard;

  setUp(() {
    imports = _Imports();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(TestProfiles.new),
        profilesActionProvider.overrideWith(() => imports),
      ],
    );
    globalState.container = container;
    clipboard = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') return {'text': clipboard};
          return null;
        });
  });

  tearDown(() {
    container.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(
          locale: const Locale('en'),
          child: Center(child: SizedBox(width: 600, child: child)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<WidgetRef> scope(WidgetTester tester) async {
    late WidgetRef scope;
    await pump(
      tester,
      Consumer(
        builder: (_, ref, _) {
          scope = ref;
          return const SizedBox();
        },
      ),
    );
    return scope;
  }

  testWidgets('successful import survives another profile being deleted', (
    tester,
  ) async {
    const link = 'https://example.com/subscription/receipt-success';
    final ref = await scope(tester);
    container.read(profilesProvider.notifier).put(_profile(2, 'old'));
    final result = vpsImportLink(ref, link);
    await container.read(profilesProvider.notifier).del(2);
    imports.receipt.complete(_profile(1, link));
    expect(await result, VpsImportResult.added);
    expect(container.read(profilesProvider).single.id, 1);
  });

  testWidgets(
    'another added profile cannot turn a cancelled import into success',
    (tester) async {
      final ref = await scope(tester);
      final result = vpsImportLink(
        ref,
        'https://example.com/subscription/cancelled',
      );
      container.read(profilesProvider.notifier).put(_profile(2, 'unrelated'));
      imports.receipt.complete(null);
      expect(await result, VpsImportResult.failed);
    },
  );

  testWidgets(
    'closing the form does not use a disposed ref or run its callback',
    (tester) async {
      const link = 'https://example.com/subscription/closed';
      var notified = 0;
      await pump(tester, VpsImportField(onAdded: () => notified++));
      await tester.enterText(find.byType(EditableText), link);
      await tester.tap(find.widgetWithText(VpsButton, 'Import'));
      await tester.pump();
      await pump(tester, const SizedBox());
      imports.receipt.complete(_profile(1, link));
      await tester.pumpAndSettle();
      expect(notified, 0);
      expect(container.read(profilesProvider).single.url, link);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a changed clipboard needs another explicit confirmation', (
    tester,
  ) async {
    const first = 'https://example.com/subscription/first-offer';
    const second = 'https://example.com/subscription/second-offer';
    clipboard = first;
    await pump(tester, const VpsClipboardOffer());
    clipboard = second;
    await tester.tap(find.widgetWithText(VpsButton, 'Import from clipboard'));
    await tester.pumpAndSettle();
    expect(imports.links, isEmpty);
    await tester.tap(find.widgetWithText(VpsButton, 'Import from clipboard'));
    await tester.pump();
    expect(imports.links, [second]);
    imports.receipt.complete(_profile(1, second));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(VpsButton, 'Import from clipboard'),
      findsNothing,
    );
  });

  testWidgets('a new link for a dead one replaces it instead of adding', (
    tester,
  ) async {
    const dead = 'https://panel.example/s/AbCdEf0123456789xyzQ';
    const fresh = 'https://panel.example/s/ZyXwVu9876543210abcD';
    final current = _profile(7, dead);
    container.dispose();
    container = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([current])),
        profilesActionProvider.overrideWith(() => imports),
        currentProfileProvider.overrideWithValue(current),
        vpsMemberProvider.overrideWith(
          (ref) async => const VpsMemberResult(linkChanged: true),
        ),
      ],
    );
    globalState.container = container;
    await container.read(vpsMemberProvider.future);
    clipboard = fresh;
    await pump(tester, const VpsClipboardOffer());
    await tester.tap(find.widgetWithText(VpsButton, 'Replace'));
    await tester.pumpAndSettle();
    expect(imports.links, isEmpty);
    expect(imports.sources.single.id, 7);
    expect(imports.sources.single.url, fresh);
  });

  test('a discarded replacement is not a successful import', () async {
    final original = _profile(7, 'https://192.0.2.1/old');
    const link = 'https://192.0.2.1/new';
    final profiles = container.read(profilesProvider.notifier);
    profiles.put(original.copyWith(label: 'Renamed'));
    imports.replace = (_) async => false;
    expect(await vpsReplaceProfileLink(container, original, link), isNotNull);
    expect(imports.sources.single.label, 'Renamed');
    profiles.put(original.copyWith(url: 'https://192.0.2.1/other'));
    expect(await vpsReplaceProfileLink(container, original, link), isNotNull);
    expect(imports.sources, hasLength(1));
  });

  test('a late error cannot undo a separately committed link', () async {
    final original = _profile(7, 'https://192.0.2.1/old');
    const link = 'https://192.0.2.1/new';
    final profiles = container.read(profilesProvider.notifier)..put(original);
    imports.replace = (candidate) async {
      profiles.put(candidate);
      throw StateError('Late error');
    };
    expect(await vpsReplaceProfileLink(container, original, link), isNotNull);
    expect(container.read(profilesProvider).single.url, link);
  });

  testWidgets('an ordinary replacement clipboard clears the stale offer', (
    tester,
  ) async {
    clipboard = 'https://example.com/subscription/stale-offer';
    await pump(tester, const VpsClipboardOffer());
    clipboard = 'ordinary text';
    await tester.tap(find.widgetWithText(VpsButton, 'Import from clipboard'));
    await tester.pumpAndSettle();
    expect(imports.links, isEmpty);
    expect(
      find.widgetWithText(VpsButton, 'Import from clipboard'),
      findsNothing,
    );
  });

  testWidgets(
    'a failed replace releases the form without showing its exception',
    (tester) async {
      const link = 'https://example.com/subscription/keep-input';
      await pump(
        tester,
        VpsImportField(replace: (_) async => throw StateError('REDACTED')),
      );
      await tester.enterText(find.byType(EditableText), link);
      await tester.tap(find.widgetWithText(VpsButton, 'Replace'));
      await tester.pumpAndSettle();
      expect(find.textContaining('REDACTED'), findsNothing);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        link,
      );
      expect(
        tester
            .widget<VpsButton>(find.widgetWithText(VpsButton, 'Replace'))
            .onTap,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
