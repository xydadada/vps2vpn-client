import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:code_forge/code_forge.dart';
import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/interface.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/pages/editor.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/profiles/edit.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../helpers/app_paths.dart';
import '../helpers/context_menu.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';
import '../plugins/code_forge/support.dart' show initEditorNative, settle;

class _Core extends Mock implements CoreHandlerInterface {}

class _NoopSetup extends SetupAction {
  @override
  void autoApplyProfile() {}
}

final class _PickedFile extends PlatformFile {
  final Uint8List data = Uint8List.fromList(utf8.encode('mode: direct\n'));

  @override
  Future<Uint8List> readAsBytes() async => data;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _PickedFile();
}

void main() {
  setUpAll(initEditorNative);

  testWidgets(
    'a file validating during a source change cannot replace the new config',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('profile_draft');
      addTearDown(() => directory.deleteSync(recursive: true));
      final profile = Profile.normal(
        label: 'Remote',
        url: 'https://sub.example.invalid/old',
      ).copyWith(autoUpdate: false);
      final file = (await tester.runAsync(() async {
        await useAppPaths(directory);
        return (await profile.file).writeAsString('mode: rule\n');
      }))!;
      final previousPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _Picker();
      addTearDown(() => FilePickerPlatform.instance = previousPicker);
      final core = _Core();
      final release = Completer<String?>();
      var validating = false;
      when(() => core.validateConfig(any())).thenAnswer((_) {
        validating = true;
        return release.future;
      });
      final container = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([profile])),
          coreHandlerProvider.overrideWithValue(CoreController.scoped(core)),
          setupActionProvider.overrideWith(_NoopSetup.new),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(() async => tester.pumpWidget(const SizedBox()));
      globalState.container = container;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(
            locale: const Locale('en'),
            child: EditProfileView(profile: profile),
          ),
        ),
      );
      await settle(tester);
      final l10n = currentAppLocalizations;
      await rightClick(
        tester,
        find.widgetWithText(DecorationListItem, l10n.profile),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.upload));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(l10n.save));
      for (var i = 0; i < 60 && !validating; i++) {
        await settle(tester, 1);
      }
      verify(() => core.validateConfig(any())).called(1);
      final moved = profile.copyWith(url: 'https://sub.example.invalid/new');
      container.read(profilesProvider.notifier).put(moved);
      await tester.runAsync(() => file.writeAsString('mode: global\n'));
      release.complete(null);
      final conflict = find.text(l10n.profileEditConflict);
      for (var i = 0; i < 60 && conflict.evaluate().isEmpty; i++) {
        await settle(tester, 1);
      }
      expect(conflict, findsOneWidget);
      expect(container.read(profilesProvider).single, moved);
      expect(await tester.runAsync(file.readAsString), 'mode: global\n');
    },
  );

  for (final editedBeforeUpload in [false, true]) {
    testWidgets(
      'editing opens uploaded bytes, prior edit: $editedBeforeUpload',
      (tester) async {
        final directory = Directory.systemTemp.createTempSync('profile_draft');
        addTearDown(() => directory.deleteSync(recursive: true));
        final profile = Profile.normal(label: 'Local profile');
        final file = (await tester.runAsync(() async {
          await useAppPaths(directory);
          final file = await profile.file;
          await file.parent.create(recursive: true);
          await file.writeAsString('mode: rule\n');
          return file;
        }))!;
        final previousPicker = FilePickerPlatform.instance;
        FilePickerPlatform.instance = _Picker();
        addTearDown(() => FilePickerPlatform.instance = previousPicker);
        final container = ProviderContainer(
          overrides: [setupActionProvider.overrideWith(_NoopSetup.new)],
        );
        addTearDown(container.dispose);
        addTearDown(() async => tester.pumpWidget(const SizedBox()));
        globalState.container = container;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              locale: const Locale('en'),
              child: EditProfileView(profile: profile),
            ),
          ),
        );
        await settle(tester, 20);
        final row = find.widgetWithText(
          DecorationListItem,
          currentAppLocalizations.profile,
        );
        if (editedBeforeUpload) {
          await tester.tap(row);
          await settle(tester, 20);
          final context = tester.element(find.byType(EditorPage));
          Navigator.of(
            context,
          ).pop(Uint8List.fromList(utf8.encode('mode: global\n')));
          await settle(tester, 20);
        }
        await rightClick(tester, row);
        await settle(tester, 10);
        await tester.tap(find.text(currentAppLocalizations.upload));
        await settle(tester, 10);
        await tester.tap(row);
        await settle(tester, 20);
        expect(tester.takeException(), isNull);
        final editor = tester.widget<CodeForge>(find.byType(CodeForge));
        expect(editor.controller.text, 'mode: direct\n');
        expect(await tester.runAsync(file.readAsString), 'mode: rule\n');
      },
    );
  }
}
