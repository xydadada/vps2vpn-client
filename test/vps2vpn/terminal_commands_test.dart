import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:fl_clash/vps2vpn/mine.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

void main() {
  for (final zh in [false, true]) {
    testWidgets(
      'terminal shortcuts respect authentication in ${zh ? 'zh' : 'en'}',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 1200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = ProviderContainer(
          overrides: [
            profilesProvider.overrideWith(TestProfiles.new),
            vpsMemberProvider.overrideWith((ref) async => null),
            localIpProvider.overrideWithValue(null),
          ],
        );
        addTearDown(container.dispose);
        globalState.container = container;
        container
            .read(viewSizeProvider.notifier)
            .update((_) => const Size(1200, 1200));
        final clipboard = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard.add((call.arguments as Map)['text'] as String);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: TestApp(
              locale: Locale(zh ? 'zh' : 'en'),
              child: const VpsMePage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final powershell = find.ancestor(
          of: find.text('PowerShell'),
          matching: find.byType(VpsButton),
        );
        await tester.ensureVisible(powershell);
        final oldCopy = tester.widget<VpsButton>(powershell).onTap!;
        container
            .read(networkSettingProvider.notifier)
            .update(
              (s) => s.copyWith(
                authentication: const AuthenticationProps(
                  enable: true,
                  username: 'REDACTED',
                  password: 'REDACTED',
                ),
              ),
            );
        oldCopy();
        await tester.pumpAndSettle();
        expect(clipboard, isEmpty);
        for (final label in ['PowerShell', 'CMD', 'Bash']) {
          final button = find.ancestor(
            of: find.text(label),
            matching: find.byType(VpsButton),
          );
          expect(tester.widget<VpsButton>(button).onTap, isNull);
        }
        expect(
          find.textContaining(
            zh ? '代理已开启认证' : 'Proxy authentication is enabled',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('REDACTED'), findsNothing);
        container
            .read(networkSettingProvider.notifier)
            .update(
              (s) => s.copyWith(
                authentication: s.authentication.copyWith(enable: false),
              ),
            );
        await tester.pumpAndSettle();
        await tester.tap(powershell);
        await tester.pumpAndSettle();
        expect(clipboard, hasLength(1));
        expect(clipboard.single, contains('HTTP_PROXY'));
        expect(clipboard.single, isNot(contains('REDACTED')));
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 3));
      },
    );
  }
}
