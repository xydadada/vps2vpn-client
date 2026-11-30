import 'dart:async';

import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/vps2vpn/claude_check.dart';
import 'package:fl_clash/vps2vpn/exit_check.dart';
import 'package:fl_clash/vps2vpn/probe_process.dart';
import 'package:fl_clash/vps2vpn/terminal_proxy.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  test(
    'registry defaults preserve all relevant keys without choosing a terminal',
    () {
      final values = vpsProxyRegistryValues(r'''
HKEY_CURRENT_USER\Environment
    Path    REG_EXPAND_SZ    %USERPROFILE%\bin
    https_proxy    REG_SZ    http://127.0.0.1:7890
    HTTP_PROXY    REG_SZ    http://example.com:8080
    NO_PROXY    REG_SZ    *
    ALL_PROXY    REG_EXPAND_SZ    %REDACTED%
''');
      expect(
        values.keys,
        unorderedEquals(['HTTPS_PROXY', 'HTTP_PROXY', 'NO_PROXY', 'ALL_PROXY']),
      );
      expect(values['HTTPS_PROXY'], 'http://127.0.0.1:7890');
      final source = VpsProxyEnvironment(values);
      expect(source.conflict, isTrue);
      expect(source.hasBypass, isTrue);
      expect(source.assess(7890), VpsProxyEvidenceKind.uncertain);
    },
  );

  test(
    'case conflicts are visible and Claude documented lower-case order is preserved',
    () {
      final source = VpsProxyEnvironment({
        'HTTPS_PROXY': 'http://example.com:8080',
        'https_proxy': 'http://127.0.0.1:7890',
      });
      expect(source.selected, 'http://127.0.0.1:7890');
      expect(source.conflict, isTrue);
      expect(source.assess(7890), VpsProxyEvidenceKind.uncertain);
    },
  );

  test(
    'matching an address never verifies protocol, authentication, or routing',
    () {
      for (final value in [
        'http://127.0.0.1:7890',
        'HTTP://LOCALHOST:7890',
        'http://[::1]:7890/',
      ]) {
        expect(
          VpsProxyEnvironment({'HTTPS_PROXY': value}).assess(7890),
          VpsProxyEvidenceKind.localAddress,
        );
      }
      for (final value in [
        'socks5://127.0.0.1:7890',
        'https://127.0.0.1:7890',
        'http://REDACTED:REDACTED@127.0.0.1:7890',
        '127.0.0.1:7890',
        'http://127.0.0.1:7890/path',
        'http://127.0.0.1:7890?REDACTED',
        'http://127.0.0.1:7890#REDACTED',
        'http://127.0.0.1:99999',
        '%REDACTED%',
      ]) {
        expect(
          VpsProxyEnvironment({'HTTPS_PROXY': value}).assess(7890),
          VpsProxyEvidenceKind.uncertain,
          reason: value,
        );
      }
      expect(
        VpsProxyEnvironment({
          'ALL_PROXY': 'http://127.0.0.1:7890',
        }).assess(7890),
        VpsProxyEvidenceKind.uncertain,
      );
      expect(
        VpsProxyEnvironment({
          'HTTPS_PROXY': 'http://127.0.0.1:7890',
          'NO_PROXY': '*',
        }).assess(7890),
        VpsProxyEvidenceKind.uncertain,
      );
      expect(
        VpsProxyEnvironment({
          'HTTPS_PROXY': 'http://example.com:7890',
        }).assess(7890),
        VpsProxyEvidenceKind.otherAddress,
      );
      expect(VpsProxyEnvironment({}).assess(7890), VpsProxyEvidenceKind.absent);
    },
  );

  for (final failed in [false, true]) {
    test(
      'empty or failed user lookup keeps the inherited snapshot ($failed)',
      () async {
        final container = ProviderContainer(
          overrides: [
            vpsProcessEnvironmentProvider.overrideWithValue({
              'HTTPS_PROXY': 'http://127.0.0.1:7890',
            }),
            vpsRegistryProxyReaderProvider.overrideWithValue((_) async {
              if (failed) throw const FormatException('REDACTED');
              return '    Path    REG_SZ    REDACTED\n';
            }),
          ],
        );
        addTearDown(container.dispose);
        final result = await container.read(
          vpsTerminalProxyEvidenceProvider.future,
        );
        expect(
          result.appEnvironment.assess(7890),
          VpsProxyEvidenceKind.localAddress,
        );
        expect(result.registryAttempted, isTrue);
        expect(
          result.userDefaults?.assess(7890),
          failed ? isNull : VpsProxyEvidenceKind.absent,
        );
      },
    );
  }

  test(
    'an invalidated generation is cancelled and cannot replace a newer answer',
    () async {
      final requests = <Completer<String>>[];
      final cancellations = <VpsProbeCancellation>[];
      final container = ProviderContainer(
        overrides: [
          vpsProcessEnvironmentProvider.overrideWithValue({}),
          vpsRegistryProxyReaderProvider.overrideWithValue((cancel) {
            final request = Completer<String>();
            requests.add(request);
            cancellations.add(cancel);
            return request.future;
          }),
        ],
      );
      addTearDown(container.dispose);
      final sub = container.listen(vpsTerminalProxyEvidenceProvider, (_, _) {});
      addTearDown(sub.close);
      container.read(vpsTerminalProxyEvidenceProvider);
      container.invalidate(vpsTerminalProxyEvidenceProvider);
      final current = container.read(vpsTerminalProxyEvidenceProvider.future);
      expect(cancellations.first.cancelled, isTrue);
      expect(requests, hasLength(2));
      requests.last.complete(
        '    HTTPS_PROXY    REG_SZ    http://127.0.0.1:7890\n',
      );
      expect(
        (await current).userDefaults!.assess(7890),
        VpsProxyEvidenceKind.localAddress,
      );
      requests.first.complete(
        '    HTTPS_PROXY    REG_SZ    http://example.com:8080\n',
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        container
            .read(vpsTerminalProxyEvidenceProvider)
            .requireValue
            .userDefaults!
            .assess(7890),
        VpsProxyEvidenceKind.localAddress,
      );
      sub.close();
      await container.pump();
      expect(cancellations.last.cancelled, isTrue);
    },
  );

  testWidgets(
    'the report names sources and never marks a terminal connection verified',
    (tester) async {
      List<VpsFinding> rows = [];
      await tester.pumpWidget(
        TestApp(
          includeNavigatorKey: false,
          locale: const Locale('en'),
          child: Builder(
            builder: (context) {
              rows = vpsClaudeFindings(
                context,
                claude: const ProbeEntry(phase: ProbePhase.empty),
                exit: null,
                general: null,
                traces: null,
                terminalProxy: AsyncData(
                  VpsTerminalProxyEvidence(
                    appEnvironment: VpsProxyEnvironment({
                      'HTTPS_PROXY': 'http://REDACTED:REDACTED@127.0.0.1:7890',
                    }),
                    registryAttempted: true,
                    userDefaults: VpsProxyEnvironment({
                      'HTTPS_PROXY': 'http://127.0.0.1:7890',
                    }),
                  ),
                ),
                port: 7890,
              );
              return Text(
                rows.map((row) => '${row.title}: ${row.value}').join('\n'),
              );
            },
          ),
        ),
      );
      expect(
        find.textContaining('Windows user proxy defaults'),
        findsOneWidget,
      );
      expect(find.textContaining('inherited by this app'), findsOneWidget);
      expect(find.textContaining('Cannot confirm here'), findsOneWidget);
      expect(find.textContaining('REDACTED'), findsNothing);
      expect(rows.every((row) => row.level != VpsFindingLevel.good), isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
