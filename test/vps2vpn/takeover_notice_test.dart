import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/takeover.dart';
import 'package:fl_clash/vps2vpn/takeover_notice.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';

void main() {
  for (final locale in ['en', 'zh']) {
    testWidgets('closed apps do not assert network ownership in $locale', (
      tester,
    ) async {
      vpsTakeoverReport.value = const VpsTakeoverReport(
        closed: ['Example App'],
      );
      addTearDown(() => vpsTakeoverReport.value = const VpsTakeoverReport());
      await tester.pumpWidget(
        TestApp(
          locale: Locale(locale),
          wrapInProviderScope: true,
          overrides: [isStartProvider.overrideWithValue(false)],
          child: const HostScaffold(body: VpsTakeoverNotice()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(locale == 'zh' ? '已退出 Example App' : 'Closed Example App'),
        findsOneWidget,
      );
      expect(find.textContaining('接管'), findsNothing);
      expect(find.textContaining('runs your network'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
